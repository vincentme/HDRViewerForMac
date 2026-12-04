import Foundation
import ImageIO
import CoreGraphics
import CoreImage

/// 已解码图像入口：缓存命中、预取策略和内存预算在 `DecodedImageCache`，
/// 队列 / 在途任务 / 取消在 `DecodeScheduler`，这里只做组合。
final class ImageLoader {
    private let cache = DecodedImageCache()
    private let scheduler = DecodeScheduler()

    /// 预取解码完成（主线程）；上层可据此后台生成 SDR→HDR gain map。
    var onPrefetched: ((ImageItem, LoadedImage) -> Void)?

    init() {
        scheduler.onDecoded = { [weak self] loaded, item, key, isUser in
            guard let self else { return }
            let location = self.cache.store(loaded, key: key)
            if isUser, location == .large {
                self.cache.pin(key: key)
            }
            #if DEBUG
            let extent = loaded.image.extent
            NSLog("[HDRViewer] memory footprint=\(Self.footprintMB())MB image=\(Int(extent.width))x\(Int(extent.height))")
            #endif
            if isUser {
                NSLog("[HDRViewer] loaded \(item.displayPath)")
            } else {
                NSLog("[HDRViewer] prefetched \(item.displayPath)")
                self.onPrefetched?(item, loaded)
            }
        }
        scheduler.onFailure = { item, error in
            NSLog("[HDRViewer] decode failed \(item.displayPath): \(error.localizedDescription)")
        }
        applyMemoryBudget()
    }

    /// 缓存、调度表和取消状态都按主线程设计；后台结果统一 hop 回主线程。
    private func assertMainThread() {
        dispatchPrecondition(condition: .onQueue(.main))
    }

    /// 应用设置里的内存上限；改设置后立即生效并裁掉多余缓存。
    func applyMemoryBudget() {
        assertMainThread()
        cache.applyBudget(totalBytes: MemoryCachePreferences.configuredBytes)
    }

    // MARK: - 同步命中

    /// 内存里已有可直接显示的图像时返回它，并作废上一个用户解码任务。
    /// 调用方据此跳过「正在解码」和预览，切换时不闪提示。
    func takeImmediate(item: ImageItem) -> LoadedImage? {
        assertMainThread()
        let key = Self.cacheKey(for: item)
        guard let loaded = cache.immediateImage(for: key) else { return nil }

        scheduler.cancelCurrentUserRequest()
        cache.pin(key: key)
        NSLog("[HDRViewer] memory hit \(item.displayPath)")
        return loaded
    }

    /// 已缓存的代理图；预取/上次浏览可直接复用。
    func takePreview(item: ImageItem) -> LoadedImage? {
        assertMainThread()
        let key = Self.previewCacheKey(for: item)
        guard let loaded = cache.immediateImage(for: key) else { return nil }

        scheduler.cancelCurrentUserRequest()
        NSLog("[HDRViewer] preview memory hit \(item.displayPath)")
        return loaded
    }

    /// 只读探测：返回已缓存的全尺寸或预览图，不取消任务、不改变 LRU。
    /// 幻灯片用它判断下一张是否已经解码完成。
    func cachedImage(for item: ImageItem) -> LoadedImage? {
        assertMainThread()
        if let loaded = cache.peekImage(for: Self.cacheKey(for: item)) {
            return loaded
        }
        return cache.peekImage(for: Self.previewCacheKey(for: item))
    }

    // MARK: - 用户请求

    func load(
        item: ImageItem,
        maxDimension: Int = DecodePreferences.maxDecodeDimension,
        completion: @escaping (Result<LoadedImage, Error>) -> Void
    ) {
        assertMainThread()
        let key = Self.cacheKey(for: item)
        let generation = scheduler.beginUserRequest(key: key)

        if let loaded = cache.immediateImage(for: key) {
            cache.pin(key: key)
            NSLog("[HDRViewer] cache hit \(item.displayPath)")
            completion(.success(loaded))
            return
        }

        scheduler.load(
            item: item,
            key: key,
            generation: generation,
            maxDimension: maxDimension,
            completion: completion
        )
    }

    /// 大图首帧：固定按预览尺寸解码，不写全尺寸缓存。
    func loadPreview(item: ImageItem, completion: @escaping (Result<LoadedImage, Error>) -> Void) {
        assertMainThread()
        let key = Self.previewCacheKey(for: item)
        let generation = scheduler.beginUserRequest(key: key)

        if let loaded = cache.immediateImage(for: key) {
            NSLog("[HDRViewer] preview cache hit \(item.displayPath)")
            completion(.success(loaded))
            return
        }

        scheduler.load(
            item: item,
            key: key,
            generation: generation,
            maxDimension: DecodePreferences.previewMaxDimension,
            completion: completion
        )
    }

    func loadFull(item: ImageItem, completion: @escaping (Result<LoadedImage, Error>) -> Void) {
        load(item: item, maxDimension: DecodePreferences.maxDecodeDimension, completion: completion)
    }

    /// 只对静态 ImageIO 大图做两阶段；“大”按像素数而不是文件大小判断。
    static func shouldUseProxy(for item: ImageItem) -> Bool {
        let ext = item.url.pathExtension.lowercased()
        guard ext != "jxl", !RawImageDecoder.supportedExtensions.contains(ext) else {
            return false
        }

        guard let source = CGImageSourceCreateWithURL(item.url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              CGImageSourceGetCount(source) == 1
        else { return false }

        let pixels = width * height
        return pixels > DecodePreferences.proxyPixelThreshold
            && max(width, height) > DecodePreferences.previewMaxDimension
    }

    // MARK: - 预取

    /// 预解码移动方向上的多张图。`keeping` 是当前正在加载/显示的图，
    /// 即使不在窗口内也不能取消它的在途解码。
    func prefetch(items: [ImageItem], keeping: ImageItem?, force: Bool = false) {
        assertMainThread()
        guard force || PrefetchPreferences.imagePrefetchEnabled,
              !MemoryPressureMonitor.shared.shouldPausePrefetch
        else { return }

        let keepKey = keeping.map { Self.cacheKey(for: $0) }
        var requests: [DecodeScheduler.PrefetchRequest] = []

        for item in items {
            let maxDimension = Self.shouldUseProxy(for: item)
                ? DecodePreferences.previewMaxDimension
                : DecodePreferences.maxDecodeDimension
            let key = maxDimension == DecodePreferences.previewMaxDimension
                ? Self.previewCacheKey(for: item)
                : Self.cacheKey(for: item)

            // 已在槽位里：刷新 LRU，并把已解码结果交给 SDR→HDR 预取。
            // 用户可能在图片已经缓存后才打开全局开关，这条路径保证不会漏生成。
            if let cached = cache.immediateImage(for: key) {
                onPrefetched?(item, cached)
                continue
            }

            // 预取大图时只预取低分辨率代理，避免把整张 48MP 图提前压进缓存。
            let estimatedBytes = Self.estimatedDecodedBytes(
                for: item.url,
                maxDimension: maxDimension
            ) ?? Int.max
            guard estimatedBytes <= cache.maxLargeItemCost else { continue }

            requests.append(DecodeScheduler.PrefetchRequest(
                item: item,
                key: key,
                maxDimension: maxDimension
            ))
        }

        scheduler.prefetch(items: requests, keepingKey: keepKey)
    }

    func cancelPrefetch() {
        assertMainThread()
        scheduler.cancelPrefetch()
    }

    /// 清空预览 / 切换根目录时调用：取消用户与预取任务，并作废所有在途回调。
    /// 只取消预取不够——已开始的用户解码仍会回调并重绘旧图。
    func cancelAllRequests() {
        assertMainThread()
        scheduler.cancelAllRequests()
        cache.pin(key: nil)
    }

    /// 系统内存压力下优先保留当前图，裁掉非当前图的大图缓存。
    func trimMemoryCache(level: MemoryPressureLevel, keeping item: ImageItem?) {
        assertMainThread()
        guard level != .normal else { return }

        var keys = Set<String>()
        if let item {
            keys.insert(Self.cacheKey(for: item))
            keys.insert(Self.previewCacheKey(for: item))
        }
        let fraction = level == .critical ? 0 : 0.5
        cache.trimNonCurrent(toFraction: fraction, keeping: keys)
        NSLog(
            "[HDRViewer] memory pressure \(level == .critical ? "critical" : "warning") trim cache to \(Int(fraction * 100))%"
        )
    }

    private static func cacheKey(for item: ImageItem) -> String {
        item.identity.cacheKey
    }

    private static func previewCacheKey(for item: ImageItem) -> String {
        "\(item.identity.cacheKey)|preview\(DecodePreferences.previewMaxDimension)"
    }

    /// 只读文件头估算解码后的字节数，避免预取超大图。
    private static func estimatedDecodedBytes(for url: URL, maxDimension: Int) -> Int? {
        if url.pathExtension.lowercased() == "jxl" {
            guard let size = JXLImageDecoder.imageSize(url: url) else { return nil }
            let factor = JXLImageDecoder.proxyFactor(
                width: size.width,
                height: size.height,
                maxDimension: maxDimension
            )
            return (size.width / factor) * (size.height / factor) * 8
        }

        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        else { return nil }
        let factor: Int
        if maxDimension > 0 {
            let longest = max(width, height)
            if longest > maxDimension {
                let ratio = Double(longest) / Double(maxDimension)
                var powerOfTwo = 1
                while Double(powerOfTwo) < ratio { powerOfTwo <<= 1 }
                factor = powerOfTwo
            } else {
                factor = 1
            }
        } else {
            factor = 1
        }
        return (width / factor) * (height / factor) * 8
    }

    #if DEBUG
    /// 当前进程的物理占用（MB），用于大图内存回归。
    static func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return -1 }
        return Int(info.phys_footprint / 1024 / 1024)
    }
    #endif
}
