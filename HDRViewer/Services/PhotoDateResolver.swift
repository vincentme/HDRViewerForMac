import Foundation
import CoreGraphics
import ImageIO

/// 为网格分组解析照片日期。
///
/// 优先级：EXIF 拍摄时间 → 文件修改时间 → 文件创建时间。
/// 修改时间通常比创建时间更接近原始拍摄/导出时间，复制或导入后也不容易被重置。
/// 解析结果按 `ImageIdentity.cacheKey` 缓存在内存，并持久化到
/// `PhotoDateStore`，切换大型目录时可以直接同步取到分组日期。
final class PhotoDateResolver {
    static let shared = PhotoDateResolver()

    private let cache = NSCache<NSString, NSDate>()
    private let store = PhotoDateStore.shared
    /// 限制并发，避免大目录一次创建上千个 ImageIO 读取任务导致风火轮。
    private let operationQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.yunlu.HDRViewer.photoDates"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 4
        return queue
    }()

    private init() {
        cache.countLimit = 8192
    }

    /// 同步读取已缓存的日期；内存没有时再批量查持久化缓存。
    /// 大型目录切回来时用这个结果直接分组，避免先用修改时间重排。
    func cachedDates(for items: [ImageItem]) -> [String: Date] {
        var result: [String: Date] = [:]
        var missingKeys: [String] = []
        var seen = Set<String>()

        for item in items {
            let key = item.identity.cacheKey
            guard seen.insert(key).inserted else { continue }
            if let cached = cache.object(forKey: key as NSString) {
                result[key] = cached as Date
            } else {
                missingKeys.append(key)
            }
        }

        guard !missingKeys.isEmpty else { return result }
        let persisted = store.dates(for: missingKeys)
        for (key, date) in persisted {
            cache.setObject(date as NSDate, forKey: key as NSString)
            result[key] = date
        }
        return result
    }

    func resolve(
        items: [ImageItem],
        completion: @escaping ([String: Date]) -> Void
    ) {
        // 切目录/切模式时取消上一批未开始的读取；旧回调由调用方 token 丢弃。
        operationQueue.cancelAllOperations()

        var results = cachedDates(for: items)
        var missing: [ImageItem] = []
        var seen = Set<String>()

        for item in items {
            let key = item.identity.cacheKey
            guard seen.insert(key).inserted else { continue }
            if results[key] == nil {
                missing.append(item)
            }
        }

        guard !missing.isEmpty else {
            DispatchQueue.main.async { completion(results) }
            return
        }

        let group = DispatchGroup()
        let resultLock = NSLock()
        for item in missing {
            let operation = BlockOperation()
            operation.addExecutionBlock { [weak self, weak operation] in
                guard let self, operation?.isCancelled != true else { return }
                let key = item.identity.cacheKey
                let date = self.readDate(for: item)
                if let date {
                    self.cache.setObject(date as NSDate, forKey: key as NSString)
                    self.store.set(date, for: key)
                    resultLock.lock()
                    results[key] = date
                    resultLock.unlock()
                }
            }
            operation.completionBlock = {
                group.leave()
            }
            group.enter()
            operationQueue.addOperation(operation)
        }
        group.notify(queue: .main) {
            completion(results)
        }
    }

    func flush() {
        store.flush()
    }

    private func readDate(for item: ImageItem) -> Date? {
        if let capture = Self.captureDate(for: item.url) {
            return capture
        }
        if let modified = item.modificationDate {
            return modified
        }
        return (try? item.url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
    }

    private static func captureDate(for url: URL) -> Date? {
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(
                  source,
                  0,
                  options as CFDictionary
              ) as? [CFString: Any]
        else { return nil }

        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let raw = exif?[kCGImagePropertyExifDateTimeOriginal]
            ?? tiff?[kCGImagePropertyTIFFDateTime]
        guard let raw else { return nil }
        return parseExifDate(raw)
    }

    /// EXIF 时间通常是相机本地时间，没有时区；按系统本地时区解释即可。
    static func parseExifDate(_ raw: Any) -> Date? {
        let text: String
        if let value = raw as? String {
            text = value
        } else if let value = raw as? NSNumber {
            text = value.stringValue
        } else {
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 19 else { return nil }

        let parts = trimmed.prefix(19).split(separator: " ")
        guard parts.count == 2 else { return nil }
        let dateParts = parts[0].split(separator: ":")
        let timeParts = parts[1].split(separator: ":")
        guard dateParts.count == 3, timeParts.count == 3,
              let year = Int(dateParts[0]),
              let month = Int(dateParts[1]),
              let day = Int(dateParts[2]),
              let hour = Int(timeParts[0]),
              let minute = Int(timeParts[1]),
              let second = Int(timeParts[2])
        else { return nil }

        var components = DateComponents()
        components.calendar = Calendar.current
        components.timeZone = TimeZone.current
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        return Calendar.current.date(from: components)
    }
}
