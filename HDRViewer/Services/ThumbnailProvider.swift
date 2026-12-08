import AppKit
import ImageIO
import QuickLookThumbnailing

/// 缩略图生成器：内存 + 磁盘缓存，同一 key 的并发请求会合并。
///
/// 胶片条和网格视图共享同一个实例，避免两套 256MB 内存缓存；
/// ImageIO/磁盘解码放在有限并发的 OperationQueue 上，快速滚动时不会
/// 一次把整个目录的缩略图都压进 CPU/IO。
final class ThumbnailProvider {
    private let cache = NSCache<NSString, NSImage>()
    private let diskCache = ThumbnailDiskCache()
    private let workQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.yunlu.HDRViewer.thumbnail"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 4
        return queue
    }()

    /// 只在主线程访问。
    private var generation: UInt64 = 0
    /// 同一 key 正在生成时，后来者只挂回调，不重复解码。
    private var inFlight: [String: [(NSImage?) -> Void]] = [:]
    /// (内容身份, 尺寸, scale) → 磁盘 key；cell 复用时不再重复做 SHA-256。
    private var keyCache: [String: String] = [:]
    /// 生成失败的 key 在 TTL 内直接返回空，滚动时不再反复解码损坏文件。
    private var failedKeys: [String: Date] = [:]

    /// 缩略图固定按 2x 渲染：Retina 屏像素足够，切换显示器也不会产生新的缓存 key。
    private static let thumbnailScale: CGFloat = 2
    private static let failureTTL: TimeInterval = 300

    init() {
        cache.countLimit = 600
        cache.totalCostLimit = DerivedMemoryBudget.thumbnailBytes()
    }

    /// 内存缓存上限变化时立即生效；缩略图可按需重建，先整体释放。
    func applyMemoryBudget() {
        dispatchPrecondition(condition: .onQueue(.main))
        cache.totalCostLimit = DerivedMemoryBudget.thumbnailBytes()
        cache.removeAllObjects()
    }

    /// 任意线程可调用；内部会切回主线程维护请求表。
    func thumbnail(for item: ImageItem, maxPixelSize: CGFloat, completion: @escaping (NSImage?) -> Void) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.thumbnail(for: item, maxPixelSize: maxPixelSize, completion: completion)
            }
            return
        }

        let scale = Self.thumbnailScale
        let key = thumbnailKey(for: item, maxPixelSize: maxPixelSize, scale: scale)
        let cacheKey = key as NSString

        if let cached = cache.object(forKey: cacheKey) {
            completion(cached)
            return
        }

        if inFlight[key] != nil {
            inFlight[key]?.append(completion)
            return
        }

        if let failedAt = failedKeys[key],
           Date().timeIntervalSince(failedAt) < Self.failureTTL {
            completion(nil)
            return
        }
        inFlight[key] = [completion]

        let currentGeneration = generation
        let isJXL = item.url.pathExtension.lowercased() == "jxl"
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let self, operation?.isCancelled != true else { return }

            // 命中磁盘缓存时不必再解码或走 Quick Look。
            if let cgImage = self.diskCache.load(key) {
                self.finish(key: key, cgImage: cgImage, generation: currentGeneration)
                return
            }

            if isJXL {
                // JXL 没有 ImageIO 支持；用系统 Quick Look 生成缩略图，避免全量解码。
                self.generateQuickLookThumbnail(
                    for: item,
                    maxPixelSize: maxPixelSize,
                    scale: scale,
                    key: key,
                    generation: currentGeneration
                )
                return
            }

            let cgImage = Self.makeImageIOThumbnail(
                url: item.url,
                maxPixelSize: maxPixelSize,
                scale: scale
            )
            if let cgImage {
                self.diskCache.store(cgImage, key: key)
            }
            self.finish(key: key, cgImage: cgImage, generation: currentGeneration)
        }
        workQueue.addOperation(operation)
    }

    /// 换目录时丢弃上一目录在途的生成任务，保留已解码的内存缓存：
    /// 来回切目录时可见缩略图能直接命中，不必重新读磁盘或解码。
    func cancelPendingRequests() {
        dispatchPrecondition(condition: .onQueue(.main))
        generation &+= 1
        inFlight.removeAll()
        workQueue.cancelAllOperations()
    }

    /// 系统内存压力下只裁内存缓存，不动磁盘与在途任务。
    func trimMemoryCache() {
        dispatchPrecondition(condition: .onQueue(.main))
        cache.removeAllObjects()
    }

    func diskCacheSize(completion: @escaping (Int64) -> Void) {
        diskCache.size(completion: completion)
    }

    /// 清空内存和磁盘缓存，回调返回释放的磁盘字节数。
    func clearDiskCache(completion: @escaping (Int64) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        cancelPendingRequests()
        failedKeys.removeAll()
        cache.removeAllObjects()
        diskCache.removeAll(completion: completion)
    }

    // MARK: - 内部

    /// 缩略图 key 只取决于内容身份和尺寸档位，按这三元组记忆化。
    private func thumbnailKey(for item: ImageItem, maxPixelSize: CGFloat, scale: CGFloat) -> String {
        let pixelSize = Int(maxPixelSize.rounded())
        let scaleValue = Int(scale.rounded())
        let memo = "\(item.cacheKey)|\(pixelSize)|\(scaleValue)"
        if let cached = keyCache[memo] {
            return cached
        }
        let key = diskCache.key(identity: item.cacheKey, pixelSize: pixelSize, scale: scaleValue)
        if keyCache.count >= 4096 {
            keyCache.removeAll(keepingCapacity: true)
        }
        keyCache[memo] = key
        return key
    }

    private func finish(key: String, cgImage: CGImage?, generation: UInt64) {
        DispatchQueue.main.async { [weak self] in
            self?.finishOnMain(key: key, cgImage: cgImage, generation: generation)
        }
    }

    private func finishOnMain(key: String, cgImage: CGImage?, generation: UInt64) {
        dispatchPrecondition(condition: .onQueue(.main))
        // 清理缓存/换目录后到达的旧结果直接丢弃。必须先判 generation 再取
        // inFlight：否则旧回调会误删清理后同 key 的新请求，单元格永远停在占位图。
        guard self.generation == generation else { return }
        if cgImage == nil {
            failedKeys[key] = Date()
            // 极端情况下避免失败表无限增长。
            if failedKeys.count > 2048 {
                failedKeys.removeAll()
            }
        } else {
            failedKeys.removeValue(forKey: key)
        }
        let callbacks = inFlight.removeValue(forKey: key) ?? []
        let image = cgImage.map { cacheImage($0, key: key as NSString) }
        callbacks.forEach { $0(image) }
    }

    private func cacheImage(_ cgImage: CGImage, key: NSString) -> NSImage {
        let image = NSImage(
            cgImage: cgImage,
            size: NSSize(width: cgImage.width, height: cgImage.height)
        )
        cache.setObject(image, forKey: key, cost: cgImage.width * cgImage.height * 4)
        return image
    }

    private func generateQuickLookThumbnail(
        for item: ImageItem,
        maxPixelSize: CGFloat,
        scale: CGFloat,
        key: String,
        generation: UInt64
    ) {
        let request = QLThumbnailGenerator.Request(
            fileAt: item.url,
            size: CGSize(width: maxPixelSize, height: maxPixelSize),
            scale: scale,
            representationTypes: .thumbnail
        )

        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, error in
            DispatchQueue.main.async {
                guard let self else { return }
                let cgImage: CGImage? = {
                    guard error == nil, let image = representation?.nsImage else { return nil }
                    return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
                }()
                if let cgImage {
                    self.diskCache.store(cgImage, key: key)
                }
                // 即使超时/失败也要唤醒等待者，否则单元格会一直停在占位图。
                self.finishOnMain(key: key, cgImage: cgImage, generation: generation)
            }
        }
    }

    /// 与 Quick Look 路径保持一致：生成 `maxPixelSize × scale` 像素的缩略图。
    static func makeImageIOThumbnail(url: URL, maxPixelSize: CGFloat, scale: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize * scale
        ]

        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
