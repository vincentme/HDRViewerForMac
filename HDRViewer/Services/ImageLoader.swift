import Foundation
import ImageIO
import CoreGraphics
import CoreImage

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
    /// 用户解码队列。QoS 与 ImageIO 内部工作线程同为 utility：ImageIO 会把
    /// CGImageSourceCreateImageAtIndex 的部分工作派到 utility 线程，若这里用
    /// userInitiated 就会在等待时触发优先级反转警告（系统日志的 QoS inversion）。
    /// 用户请求的响应性由「串行队列 + 取消旧任务 + 立即缓存命中」保证，不靠 QoS 抢占。
    private let userQueue = DispatchQueue(
        label: "com.yunlu.HDRViewer.decode.user",
        qos: .utility
    )
    private let prefetchQueue = DispatchQueue(
        label: "com.yunlu.HDRViewer.decode.prefetch",
        qos: .utility,
        attributes: .concurrent
    )
    /// 预取最多两路并发；用户解码不经过这个信号量，避免高 QoS 等低 QoS 造成优先级反转。
    private let prefetchGate = DispatchSemaphore(value: 2)

    private let cache = DecodedImageCache()

    /// 在途解码，用户请求与预取共用；只在主线程读写。
    private struct DecodeJob {
        let task: DecodeTask
        var isPrefetch: Bool
        var callbacks: [(Result<LoadedImage, Error>) -> Void]
    }

    private var generation: UInt64 = 0
    private var jobs: [String: DecodeJob] = [:]
    private var userJobKey: String?

    init() {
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

        generation &+= 1
        invalidateCurrentUserJob()

        cache.pin(key: key)
        NSLog("[HDRViewer] memory hit \(item.displayPath)")
        return loaded
    }

    // MARK: - 用户请求

    func load(item: ImageItem, completion: @escaping (Result<LoadedImage, Error>) -> Void) {
        assertMainThread()
        let key = Self.cacheKey(for: item)

        generation &+= 1
        let currentGeneration = generation

        if userJobKey != key {
            invalidateCurrentUserJob()
        }

        if let loaded = cache.immediateImage(for: key) {
            cache.pin(key: key)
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
        assertMainThread()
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
            if cache.touchLarge(key: key) { continue }

            guard !cache.contains(key: key), jobs[key] == nil else { continue }

            let estimatedBytes = Self.estimatedDecodedBytes(for: item.url) ?? Int.max
            guard estimatedBytes <= cache.maxLargeItemCost else { continue }

            let task = DecodeTask()
            jobs[key] = DecodeJob(task: task, isPrefetch: true, callbacks: [])
            scheduleDecode(item: item, key: key, task: task, isPrefetch: true, on: prefetchQueue)
        }
    }

    func cancelPrefetch() {
        assertMainThread()
        cancelPrefetchJobs(except: nil)
    }

    /// 清空预览 / 切换根目录时调用：取消用户与预取任务，并作废所有在途回调。
    /// 只取消预取不够——已开始的用户解码仍会回调并重绘旧图。
    func cancelAllRequests() {
        assertMainThread()
        generation &+= 1
        invalidateCurrentUserJob()
        cancelPrefetchJobs(except: nil)
        cache.pin(key: nil)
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

            guard !task.isCancelled else { return }

            let result = Result { try DecodePipeline.decode(url: item.url, isCancelled: { task.isCancelled }) }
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
        assertMainThread()
        guard let job = jobs[key], job.task === task else { return }
        jobs.removeValue(forKey: key)
        if userJobKey == key { userJobKey = nil }

        if case .success(let loaded) = result {
            let location = cache.store(loaded, key: key)
            if !job.isPrefetch, location == .large {
                cache.pin(key: key)
            }
            #if DEBUG
            let extent = loaded.image.extent
            NSLog("[HDRViewer] memory footprint=\(Self.footprintMB())MB image=\(Int(extent.width))x\(Int(extent.height))")
            #endif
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

    private static func cacheKey(for item: ImageItem) -> String {
        item.identity.cacheKey
    }

    /// 只读文件头估算解码后的字节数，避免预取超大图。
    private static func estimatedDecodedBytes(for url: URL) -> Int? {
        if url.pathExtension.lowercased() == "jxl" {
            guard let size = JXLImageDecoder.imageSize(url: url) else { return nil }
            let factor = JXLImageDecoder.proxyFactor(
                width: size.width,
                height: size.height,
                maxDimension: DecodePreferences.maxDecodeDimension
            )
            return (size.width / factor) * (size.height / factor) * 8
        }

        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        else { return nil }
        return width * height * 8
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

    private static func isCancellation(_ error: Error) -> Bool {
        if case ImageLoadError.cancelled = error { return true }
        if case JXLDecodeError.cancelled = error { return true }
        return false
    }
}
