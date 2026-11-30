import Foundation
import ImageIO
import CoreGraphics
import CoreImage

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

    /// 缓存、调度表和取消状态都按主线程设计；后台结果统一 hop 回主线程。
    private func assertMainThread() {
        dispatchPrecondition(condition: .onQueue(.main))
    }

    /// 应用设置里的内存上限；改设置后立即生效并裁掉多余缓存。
    func applyMemoryBudget() {
        assertMainThread()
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
        assertMainThread()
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
        assertMainThread()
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
        currentLargeKey = nil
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
            if !job.isPrefetch { currentLargeKey = key }
            store(loaded, key: key)
            if !largeEntries.contains(where: { $0.key == key }) {
                currentLargeKey = nil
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
        // 大图走代理解码时，实际驻留的是代理尺寸，缓存成本要按它算。
        let extent = loaded.image.extent
        let cost = Int(max(extent.width, 1) * max(extent.height, 1)) * 8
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
