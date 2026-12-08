import AppKit
import ImageIO
import UniformTypeIdentifiers
import CryptoKit

/// 缩略图磁盘缓存：按「文件 ID + mtime + 尺寸」取 key，跨启动复用。
final class ThumbnailDiskCache {
    /// 文件名前缀带版本号：换 key 方案时旧文件不会命中，启动时统一清掉。
    /// v3：缩略图固定按 2x 生成，需要让旧的 1x 条目失效。
    private static let fileNamePrefix = "v3-"
    private static let fileExtension = "thumb"

    private let ioQueue = DispatchQueue(label: "com.yunlu.HDRViewer.thumbnail.disk", qos: .utility)
    private let directory: URL
    private let totalLimit: Int64 = 512 * 1024 * 1024
    private let trimTarget: Int64 = 256 * 1024 * 1024
    private let maxAge: TimeInterval = 60 * 24 * 60 * 60
    /// 累计字节数：写盘时累加，超过上限才做整目录扫描，去掉每 64 次写入的 stat 风暴。
    private var approximateBytes: Int64 = 0

    init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        directory = base
            .appendingPathComponent("com.yunlu.HDRViewer", isDirectory: true)
            .appendingPathComponent("Thumbnails", isDirectory: true)

        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSLog("[HDRViewer] thumbnail cache \(directory.path)")

        ioQueue.async { [weak self] in
            guard let self else { return }
            self.removeLegacyEntries()
            self.approximateBytes = self.trimIfNeeded()
        }
    }

    /// key 由内容身份（文件 ID + 修改时间）与像素尺寸组成，改名/移动后仍能命中。
    /// `identity` 直接传 `ImageItem.cacheKey`，避免每个 cell 重复构造身份字符串。
    func key(identity: String, pixelSize: Int, scale: Int) -> String {
        let raw = "\(identity)|\(pixelSize)|\(scale)"
        return SHA256.hash(data: Data(raw.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// 同步读盘，调用方需自行保证在后台队列执行。
    func load(_ key: String) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(fileURL(for: key) as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    }

    func store(_ image: CGImage, key: String) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            let url = self.fileURL(for: key)
            let oldSize = Int64(
                (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            )
            let hasAlpha = Self.hasAlpha(image)
            let type = hasAlpha ? UTType.png.identifier : UTType.jpeg.identifier

            guard let destination = CGImageDestinationCreateWithURL(
                url as CFURL,
                type as CFString,
                1,
                nil
            ) else {
                return
            }

            let options: [CFString: Any] = hasAlpha
                ? [:]
                : [kCGImageDestinationLossyCompressionQuality: 0.85]
            CGImageDestinationAddImage(destination, image, options as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return }

            // 同 key 重写时只补差额，避免累计字节数被重复计数。
            let newSize = Int64(
                (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            )
            self.approximateBytes += newSize - oldSize
            if self.approximateBytes > self.totalLimit {
                self.approximateBytes = self.trimIfNeeded()
            }
        }
    }

    /// 统计当前磁盘占用。
    func size(completion: @escaping (Int64) -> Void) {
        ioQueue.async {
            let total = Self.directorySize(self.directory)
            DispatchQueue.main.async {
                completion(total)
            }
        }
    }

    /// 清空缓存目录，回调返回释放的字节数。
    func removeAll(completion: ((Int64) -> Void)? = nil) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            let fileManager = FileManager.default
            var released: Int64 = 0

            if let enumerator = fileManager.enumerator(
                at: self.directory,
                includingPropertiesForKeys: [.fileSizeKey],
                options: [.skipsHiddenFiles]
            ) {
                for case let url as URL in enumerator {
                    let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
                    if (try? fileManager.removeItem(at: url)) != nil {
                        released += size
                    }
                }
            }

            self.approximateBytes = 0
            NSLog("[HDRViewer] thumbnail cache cleared \(released / 1024 / 1024) MB")
            DispatchQueue.main.async {
                completion?(released)
            }
        }
    }

    private func fileURL(for key: String) -> URL {
        directory
            .appendingPathComponent(Self.fileNamePrefix + key)
            .appendingPathExtension(Self.fileExtension)
    }

    /// 删除旧 key 方案（无版本前缀）留下的文件。
    private func removeLegacyEntries() {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        var count = 0
        var released: Int64 = 0

        for case let url as URL in enumerator {
            guard url.pathExtension == Self.fileExtension,
                  !url.lastPathComponent.hasPrefix(Self.fileNamePrefix)
            else { continue }

            let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            if (try? fileManager.removeItem(at: url)) != nil {
                count += 1
                released += size
            }
        }

        if count > 0 {
            NSLog("[HDRViewer] thumbnail cache removed \(count) legacy entries (\(released / 1024 / 1024) MB)")
        }
    }

    /// 清理过期条目并按容量裁剪；返回剩余总字节数，供写入路径缓存。
    @discardableResult
    private func trimIfNeeded() -> Int64 {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return approximateBytes
        }

        var entries: [(url: URL, size: Int64, date: Date)] = []
        var total: Int64 = 0
        let now = Date()

        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = values.fileSize
            else { continue }

            let date = values.contentModificationDate ?? .distantPast
            if now.timeIntervalSince(date) > maxAge {
                try? fileManager.removeItem(at: url)
                continue
            }

            entries.append((url, Int64(size), date))
            total += Int64(size)
        }

        guard total > totalLimit else { return total }

        for entry in entries.sorted(by: { $0.date < $1.date }) {
            guard total > trimTarget else { break }
            try? fileManager.removeItem(at: entry.url)
            total -= entry.size
        }

        NSLog("[HDRViewer] thumbnail cache trimmed to \(total / 1024 / 1024) MB")
        return total
    }

    private static func directorySize(_ directory: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var total: Int64 = 0
        for case let url as URL in enumerator {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }

    private static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        default:
            return true
        }
    }
}
