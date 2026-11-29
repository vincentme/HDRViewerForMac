import Foundation
import ImageIO
import CoreGraphics
import CoreImage

enum ImageLoadError: LocalizedError {
    case cannotOpen
    case cannotDecode
    case cancelled

    var errorDescription: String? {
        switch self {
        case .cannotOpen:
            return "无法打开文件"
        case .cannotDecode:
            return "无法解码图像"
        case .cancelled:
            return "已取消解码"
        }
    }
}

struct LoadedImage {
    let image: CIImage
    let metadata: ImageMetadata
}

enum DecodePreferences {
    static let selfFusionKey = "HDRViewer.useSelfFusion"

    /// 默认使用自研的 ISO 21496-1 融合；失败时自动回退到 ImageIO。
    static var useSelfFusion: Bool {
        UserDefaults.standard.object(forKey: selfFusionKey) as? Bool ?? true
    }
}

/// 已解码图像的内存预算。0 表示按物理内存自动取值。
enum MemoryCachePreferences {
    static let key = "HDRViewer.memoryCacheLimitBytes"

    static var storedValue: Int {
        UserDefaults.standard.integer(forKey: key)
    }

    /// 自动值取物理内存的 1/4，限制在 2–8GB。
    static var recommendedBytes: Int {
        let quarter = Int(ProcessInfo.processInfo.physicalMemory / 4)
        return min(max(quarter, 2 * 1024 * 1024 * 1024), 8 * 1024 * 1024 * 1024)
    }

    static var configuredBytes: Int {
        storedValue > 0 ? storedValue : recommendedBytes
    }

    static func set(_ bytes: Int) {
        if bytes > 0 {
            UserDefaults.standard.set(bytes, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    static func formatted(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
    }
}

/// 把总预算拆成「小图 NSCache」和「大图 LRU 槽位」两部分。
struct MemoryCacheBudget {
    let smallLimit: Int
    let largeLimit: Int
    let maxLargeItemCost: Int
    let maxLargeEntries: Int

    init(totalBytes: Int) {
        let total = max(totalBytes, 1024 * 1024 * 1024)
        smallLimit = min(total / 4, 1024 * 1024 * 1024)
        largeLimit = total - smallLimit
        maxLargeItemCost = min(2 * 1024 * 1024 * 1024, max(768 * 1024 * 1024, total / 8))
        maxLargeEntries = max(3, min(32, largeLimit / (256 * 1024 * 1024)))
    }
}

/// 可取消的解码任务。
final class DecodeTask {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

final class ImageLoader {
    private final class CachedImage {
        let loaded: LoadedImage

        init(_ loaded: LoadedImage) {
            self.loaded = loaded
        }
    }

    private let userQueue = DispatchQueue(
        label: "com.yunlu.HDRViewer.decode.user",
        qos: .userInitiated
    )
    private let prefetchQueue = DispatchQueue(
        label: "com.yunlu.HDRViewer.decode.prefetch",
        qos: .utility,
        attributes: .concurrent
    )
    /// 用户解码 + 预取的全局并发上限，保证用户请求总有一个槽位。
    private let decodeGate = DispatchSemaphore(value: 3)
    /// 预取自身最多两路并发，避免大图同时解码把内存和 CPU 吃满。
    private let prefetchGate = DispatchSemaphore(value: 2)

    private let cache = NSCache<NSString, CachedImage>()
    /// 单张小于此值的图进 `NSCache`，更大的进大图 LRU 槽位。
    private let maxSmallItemCost = 256 * 1024 * 1024
    private var smallCacheLimit = 0
    private var maxLargeItemCost = 0
    private var largeCacheLimit = 0
    private var maxLargeEntries = 0

    /// 在途解码，用户请求与预取共用；只在主线程读写。
    private struct DecodeJob {
        let task: DecodeTask
        var isPrefetch: Bool
        var callbacks: [(Result<LoadedImage, Error>) -> Void]
    }

    private struct LargeEntry {
        let key: String
        let loaded: LoadedImage
        let cost: Int
    }

    private var generation: UInt64 = 0
    private var jobs: [String: DecodeJob] = [:]
    private var userJobKey: String?
    private var largeEntries: [LargeEntry] = []
    private var currentLargeKey: String?

    init() {
        applyMemoryBudget()
    }

    /// 应用设置里的内存上限；改设置后立即生效并裁掉多余缓存。
    func applyMemoryBudget() {
        let budget = MemoryCacheBudget(totalBytes: MemoryCachePreferences.configuredBytes)
        smallCacheLimit = budget.smallLimit
        maxLargeItemCost = budget.maxLargeItemCost
        largeCacheLimit = budget.largeLimit
        maxLargeEntries = budget.maxLargeEntries

        cache.totalCostLimit = smallCacheLimit
        cache.removeAllObjects()
        trimLargeEntries()

        NSLog("[HDRViewer] memory cache total=\(MemoryCachePreferences.formatted(budget.smallLimit + budget.largeLimit)) small=\(MemoryCachePreferences.formatted(budget.smallLimit)) large=\(MemoryCachePreferences.formatted(budget.largeLimit))")
    }

    // MARK: - 同步命中

    /// 内存里已有可直接显示的图像时返回它，并作废上一个用户解码任务。
    /// 调用方据此跳过「正在解码」和预览，切换时不闪提示。
    func takeImmediate(item: ImageItem) -> LoadedImage? {
        guard let loaded = immediateImage(for: item) else { return nil }

        generation &+= 1
        invalidateCurrentUserJob()

        let key = Self.cacheKey(for: item)
        currentLargeKey = largeEntries.contains(where: { $0.key == key }) ? key : nil
        NSLog("[HDRViewer] memory hit \(item.displayPath)")
        return loaded
    }

    // MARK: - 用户请求

    func load(item: ImageItem, completion: @escaping (Result<LoadedImage, Error>) -> Void) {
        let key = Self.cacheKey(for: item)

        generation &+= 1
        let currentGeneration = generation

        if userJobKey != key {
            invalidateCurrentUserJob()
        }

        if let loaded = immediateImage(for: item) {
            currentLargeKey = largeEntries.contains(where: { $0.key == key }) ? key : nil
            NSLog("[HDRViewer] cache hit \(item.displayPath)")
            completion(.success(loaded))
            return
        }

        // 同一张图正在预取：接管这次解码，不再重新排队。
        if var job = jobs[key] {
            job.isPrefetch = false
            job.callbacks.append { [weak self] result in
                guard let self, self.generation == currentGeneration else { return }
                completion(result)
            }
            jobs[key] = job
            userJobKey = key
            NSLog("[HDRViewer] promote prefetch \(item.displayPath)")
            return
        }

        let task = DecodeTask()
        let callback: (Result<LoadedImage, Error>) -> Void = { [weak self] result in
            guard let self, self.generation == currentGeneration else { return }
            completion(result)
        }
        jobs[key] = DecodeJob(task: task, isPrefetch: false, callbacks: [callback])
        userJobKey = key
        scheduleDecode(item: item, key: key, task: task, isPrefetch: false, on: userQueue)
    }

    // MARK: - 预取

    /// 预解码移动方向上的多张图。`keeping` 是当前正在加载/显示的图，
    /// 即使不在窗口内也不能取消它的在途解码。
    func prefetch(items: [ImageItem], keeping: ImageItem?) {
        let desiredKeys = Set(items.map { Self.cacheKey(for: $0) })
        let keepKey = keeping.map { Self.cacheKey(for: $0) }

        // 只保留新窗口内的预取，反方向或已经跳过太远的任务直接取消。
        for (key, job) in jobs where job.isPrefetch && !desiredKeys.contains(key) && key != keepKey {
            job.task.cancel()
            jobs.removeValue(forKey: key)
        }

        for item in items {
            let key = Self.cacheKey(for: item)

            // 已在槽位里：刷新 LRU，避免被这次新插入的图挤掉。
            if let entryIndex = largeEntries.firstIndex(where: { $0.key == key }) {
                let entry = largeEntries.remove(at: entryIndex)
                largeEntries.append(entry)
                continue
            }

            guard cache.object(forKey: key as NSString) == nil,
                  jobs[key] == nil
            else { continue }

            let estimatedBytes = Self.estimatedDecodedBytes(for: item.url) ?? Int.max
            guard estimatedBytes <= maxLargeItemCost else { continue }

            let task = DecodeTask()
            jobs[key] = DecodeJob(task: task, isPrefetch: true, callbacks: [])
            scheduleDecode(item: item, key: key, task: task, isPrefetch: true, on: prefetchQueue)
        }
    }

    func cancelPrefetch() {
        cancelPrefetchJobs(except: nil)
    }

    private func cancelPrefetchJobs(except key: String?) {
        for (jobKey, job) in jobs where job.isPrefetch && jobKey != key {
            job.task.cancel()
            jobs.removeValue(forKey: jobKey)
        }
    }

    private func invalidateCurrentUserJob() {
        guard let key = userJobKey else { return }
        jobs[key]?.task.cancel()
        jobs.removeValue(forKey: key)
        userJobKey = nil
    }

    // MARK: - 解码调度

    private func scheduleDecode(
        item: ImageItem,
        key: String,
        task: DecodeTask,
        isPrefetch: Bool,
        on queue: DispatchQueue
    ) {
        queue.async { [weak self] in
            guard let self else { return }

            if isPrefetch {
                self.prefetchGate.wait()
            }
            defer {
                if isPrefetch { self.prefetchGate.signal() }
            }

            self.decodeGate.wait()
            defer { self.decodeGate.signal() }

            guard !task.isCancelled else { return }

            let result = Result { try Self.decode(url: item.url, isCancelled: { task.isCancelled }) }
            DispatchQueue.main.async {
                self.finishDecode(key: key, task: task, item: item, result: result)
            }
        }
    }

    private func finishDecode(
        key: String,
        task: DecodeTask,
        item: ImageItem,
        result: Result<LoadedImage, Error>
    ) {
        guard let job = jobs[key], job.task === task else { return }
        jobs.removeValue(forKey: key)
        if userJobKey == key { userJobKey = nil }

        if case .success(let loaded) = result {
            if !job.isPrefetch { currentLargeKey = key }
            store(loaded, key: key)
            if !largeEntries.contains(where: { $0.key == key }) {
                currentLargeKey = nil
            }
            if job.isPrefetch {
                NSLog("[HDRViewer] prefetched \(item.displayPath)")
            } else {
                NSLog("[HDRViewer] loaded \(item.displayPath)")
            }
        } else if case .failure(let error) = result, !Self.isCancellation(error) {
            NSLog("[HDRViewer] decode failed \(item.displayPath): \(error.localizedDescription)")
        }

        job.callbacks.forEach { $0(result) }
    }

    // MARK: - 缓存

    private func immediateImage(for item: ImageItem) -> LoadedImage? {
        let key = Self.cacheKey(for: item)
        if let cached = cache.object(forKey: key as NSString) {
            return cached.loaded
        }

        guard let index = largeEntries.firstIndex(where: { $0.key == key }) else { return nil }
        let entry = largeEntries.remove(at: index)
        largeEntries.append(entry)
        return entry.loaded
    }

    private func store(_ loaded: LoadedImage, key: String) {
        let cost = loaded.metadata.width * loaded.metadata.height * 8
        if cost <= maxSmallItemCost {
            cache.setObject(CachedImage(loaded), forKey: key as NSString, cost: cost)
            largeEntries.removeAll { $0.key == key }
            return
        }

        guard cost <= maxLargeItemCost else {
            NSLog("[HDRViewer] skip cache \(loaded.metadata.width)x\(loaded.metadata.height) \(cost / 1024 / 1024)MB")
            return
        }
        insertLargeEntry(loaded, key: key, cost: cost)
    }

    private func insertLargeEntry(_ loaded: LoadedImage, key: String, cost: Int) {
        largeEntries.removeAll { $0.key == key }
        largeEntries.append(LargeEntry(key: key, loaded: loaded, cost: cost))
        trimLargeEntries()
    }

    private func trimLargeEntries() {
        var total = largeEntries.reduce(0) { $0 + $1.cost }
        while largeEntries.count > maxLargeEntries || total > largeCacheLimit {
            guard let index = largeEntries.firstIndex(where: { $0.key != currentLargeKey }) else { break }
            total -= largeEntries[index].cost
            largeEntries.remove(at: index)
        }
    }

    private static func cacheKey(for item: ImageItem) -> String {
        "\(item.url.path)|\(item.modificationDate?.timeIntervalSince1970 ?? 0)"
    }

    /// 只读文件头估算解码后的字节数，避免预取超大图。
    private static func estimatedDecodedBytes(for url: URL) -> Int? {
        if url.pathExtension.lowercased() == "jxl" {
            guard let size = JXLImageDecoder.imageSize(url: url) else { return nil }
            return size.width * size.height * 8
        }

        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        else { return nil }
        return width * height * 8
    }

    private static func isCancellation(_ error: Error) -> Bool {
        if case ImageLoadError.cancelled = error { return true }
        if case JXLDecodeError.cancelled = error { return true }
        return false
    }

    // MARK: - 解码

    private static func decode(url: URL, isCancelled: @escaping () -> Bool) throws -> LoadedImage {
        let ext = url.pathExtension.lowercased()

        if ext == "jxl" {
            do {
                return try JXLImageDecoder.decode(url: url, isCancelled: isCancelled)
            } catch JXLDecodeError.cancelled {
                throw ImageLoadError.cancelled
            }
        }

        if isCancelled() { throw ImageLoadError.cancelled }

        if RawImageDecoder.supportedExtensions.contains(ext) {
            do {
                return try RawImageDecoder.decode(url: url)
            } catch {
                NSLog("[HDRViewer] raw decode failed \(url.lastPathComponent): \(error.localizedDescription); fallback to ImageIO")
                return try decodeWithImageIO(url: url)
            }
        }
        if ext == "jpg" || ext == "jpeg" {
            if let ultraHDR = try? UltraHDRImageDecoder.decode(url: url) {
                return ultraHDR
            }
        }

        if isCancelled() { throw ImageLoadError.cancelled }
        return try decodeWithImageIO(url: url)
    }

    private static func decodeWithImageIO(url: URL) throws -> LoadedImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw ImageLoadError.cannotOpen
        }

        if DecodePreferences.useSelfFusion, let fused = decodeWithGainMapFusion(url: url, source: source) {
            return fused
        }

        var hdrOptions: [CFString: Any] = [
            kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR
        ]
        if #available(macOS 26.0, *) {
            hdrOptions[kCGImageSourceDecodeRequestOptions] = [
                kCGComputeHDRStats: true
            ]
        }

        var cgImage: CGImage?
        if #available(macOS 15.0, *) {
            cgImage = CGImageSourceCreateImageAtIndex(source, 0, hdrOptions as CFDictionary)
        }
        if cgImage == nil {
            cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        guard let cgImage else {
            throw ImageLoadError.cannotDecode
        }

        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? cgImage.width
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? cgImage.height
        let orientationRaw = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        let orientation = CGImagePropertyOrientation(rawValue: orientationRaw) ?? .up

        let hasAlpha: Bool
        switch cgImage.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            hasAlpha = false
        default:
            hasAlpha = true
        }

        let contentHeadroom: Float
        if #available(macOS 15.0, *) {
            contentHeadroom = max(cgImage.contentHeadroom, 1.0)
        } else {
            contentHeadroom = 1.0
        }

        var gainMapSummary: GainMapSummary?
        if let info = gainMapAuxiliaryInfo(source),
           let cgMetadata = imageMetadata(info[kCGImageAuxiliaryDataInfoMetadata]),
           let parsed = GainMapMetadata.parse(cgMetadata) {
            gainMapSummary = GainMapSummary(source: "ISO 21496-1（ImageIO）", metadata: parsed)
        }

        let metadata = ImageMetadata(
            width: width,
            height: height,
            bitDepth: cgImage.bitsPerComponent,
            hasAlpha: hasAlpha,
            frameCount: CGImageSourceGetCount(source),
            colorSpaceName: colorSpaceName(for: cgImage),
            contentHeadroom: contentHeadroom,
            orientation: orientation,
            gainMap: gainMapSummary
        )

        NSLog("[HDRViewer] decoded \(url.lastPathComponent) \(width)x\(height) depth=\(cgImage.bitsPerComponent) headroom=\(contentHeadroom) space=\(metadata.colorSpaceName)")

        return LoadedImage(image: CIImage(cgImage: cgImage), metadata: metadata)
    }

    /// ISO 21496-1 / HDRToneMap 增益图自融合；没有增益图或融合失败时返回 nil。
    private static func decodeWithGainMapFusion(url: URL, source: CGImageSource) -> LoadedImage? {
        guard let info = gainMapAuxiliaryInfo(source),
              let cgMetadata = imageMetadata(info[kCGImageAuxiliaryDataInfoMetadata]),
              let gainMapMetadata = GainMapMetadata.parse(cgMetadata)
        else { return nil }

        guard let gainImage = CIImage(contentsOf: url, options: [.auxiliaryHDRGainMap: true]),
              let baseCG = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let fused = GainMapFusion.apply(
                  base: CIImage(cgImage: baseCG),
                  gainMap: gainImage,
                  metadata: gainMapMetadata
              )
        else {
            NSLog("[HDRViewer] gain map fusion failed \(url.lastPathComponent); fallback to ImageIO")
            return nil
        }

        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? baseCG.width
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? baseCG.height
        let orientationRaw = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        let orientation = CGImagePropertyOrientation(rawValue: orientationRaw) ?? .up

        let hasAlpha: Bool
        switch baseCG.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            hasAlpha = false
        default:
            hasAlpha = true
        }

        let headroom = max(gainMapMetadata.alternateHeadroomLinear, 1)
        let metadata = ImageMetadata(
            width: width,
            height: height,
            bitDepth: baseCG.bitsPerComponent,
            hasAlpha: hasAlpha,
            frameCount: CGImageSourceGetCount(source),
            colorSpaceName: colorSpaceName(for: baseCG),
            contentHeadroom: headroom,
            orientation: orientation,
            gainMap: GainMapSummary(source: "ISO 21496-1 自融合", metadata: gainMapMetadata)
        )

        NSLog("[HDRViewer] gain map fusion \(url.lastPathComponent) base=\(gainMapMetadata.baseHeadroom) alt=\(gainMapMetadata.alternateHeadroom) min=\(gainMapMetadata.gainMapMin) max=\(gainMapMetadata.gainMapMax) gamma=\(gainMapMetadata.gamma) headroom=\(headroom)")

        return LoadedImage(image: fused, metadata: metadata)
    }

    private static func gainMapAuxiliaryInfo(_ source: CGImageSource) -> [CFString: Any]? {
        for type in [kCGImageAuxiliaryDataTypeISOGainMap, kCGImageAuxiliaryDataTypeHDRGainMap] {
            guard let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, type) as? [CFString: Any] else {
                continue
            }
            if imageMetadata(info[kCGImageAuxiliaryDataInfoMetadata]) != nil {
                return info
            }
        }
        return nil
    }

    /// Swift 不允许从 Any 条件转换到 CGImageMetadata，只能按 CFTypeID 判断后强制拿到对象。
    private static func imageMetadata(_ value: Any?) -> CGImageMetadata? {
        guard let value, CFGetTypeID(value as CFTypeRef) == CGImageMetadataGetTypeID() else { return nil }
        return unsafeBitCast(value as AnyObject, to: CGImageMetadata.self)
    }

    private static func colorSpaceName(for cgImage: CGImage) -> String {
        guard let colorSpace = cgImage.colorSpace else {
            return "Unknown"
        }

        if let name = colorSpace.name as String? {
            return name
        }

        switch colorSpace.model {
        case .rgb:
            return "RGB (unnamed)"
        case .monochrome:
            return "Gray"
        case .cmyk:
            return "CMYK"
        case .lab:
            return "Lab"
        default:
            return "Color model \(colorSpace.model.rawValue)"
        }
    }
}
