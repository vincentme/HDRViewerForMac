import Foundation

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

/// 解码调度：用户请求、预取、在途去重、generation 取消和并发限制。
/// 线程契约：所有公开入口在主线程调用，解码结果统一 hop 回主线程。
final class DecodeScheduler {
    struct PrefetchRequest {
        let item: ImageItem
        let key: String
        let maxDimension: Int
    }

    /// 解码成功、仍在主线程：上层写缓存。
    var onDecoded: ((LoadedImage, ImageItem, String, Bool) -> Void)?
    /// 非取消类解码失败。
    var onFailure: ((ImageItem, Error) -> Void)?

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

    /// 在途解码，用户请求与预取共用；只在主线程读写。
    private struct Job {
        let task: DecodeTask
        var isPrefetch: Bool
        var callbacks: [(Result<LoadedImage, Error>) -> Void]
    }

    private var generation: UInt64 = 0
    private var jobs: [String: Job] = [:]
    private var userJobKey: String?

    /// 开始一次用户请求：bump generation，并取消上一张图的用户解码。
    func beginUserRequest(key: String) -> UInt64 {
        assertMainThread()
        generation &+= 1
        if userJobKey != key {
            invalidateCurrentUserJob()
        }
        return generation
    }

    /// 同一 key 正在预取时接管，否则排队解码。
    func load(
        item: ImageItem,
        key: String,
        generation: UInt64,
        maxDimension: Int = DecodePreferences.maxDecodeDimension,
        completion: @escaping (Result<LoadedImage, Error>) -> Void
    ) {
        assertMainThread()

        if var job = jobs[key] {
            job.isPrefetch = false
            job.callbacks.append { [weak self] result in
                guard let self, self.generation == generation else { return }
                completion(result)
            }
            jobs[key] = job
            userJobKey = key
            NSLog("[HDRViewer] promote prefetch \(item.displayPath)")
            return
        }

        let task = DecodeTask()
        let callback: (Result<LoadedImage, Error>) -> Void = { [weak self] result in
            guard let self, self.generation == generation else { return }
            completion(result)
        }
        jobs[key] = Job(task: task, isPrefetch: false, callbacks: [callback])
        userJobKey = key
        scheduleDecode(
            item: item,
            key: key,
            task: task,
            maxDimension: maxDimension,
            isPrefetch: false,
            on: userQueue
        )
    }

    /// 作废当前用户请求；缓存命中时用来停掉不再需要的在途解码。
    func cancelCurrentUserRequest() {
        assertMainThread()
        generation &+= 1
        invalidateCurrentUserJob()
    }

    /// 保留新窗口内的预取，取消走远 / 反方向的任务。
    func prefetch(items: [PrefetchRequest], keepingKey: String?) {
        assertMainThread()
        let desiredKeys = Set(items.map(\.key))

        for (key, job) in jobs where job.isPrefetch && !desiredKeys.contains(key) && key != keepingKey {
            job.task.cancel()
            jobs.removeValue(forKey: key)
        }

        for request in items {
            guard jobs[request.key] == nil else { continue }
            let task = DecodeTask()
            jobs[request.key] = Job(task: task, isPrefetch: true, callbacks: [])
            scheduleDecode(
                item: request.item,
                key: request.key,
                task: task,
                maxDimension: request.maxDimension,
                isPrefetch: true,
                on: prefetchQueue
            )
        }
    }

    func cancelPrefetch() {
        assertMainThread()
        cancelPrefetchJobs(except: nil)
    }

    /// 清空预览 / 切换根目录：取消用户与预取任务，并作废所有等待回调。
    func cancelAllRequests() {
        assertMainThread()
        generation &+= 1
        invalidateCurrentUserJob()
        cancelPrefetchJobs(except: nil)
    }

    private func invalidateCurrentUserJob() {
        guard let key = userJobKey else { return }
        jobs[key]?.task.cancel()
        jobs.removeValue(forKey: key)
        userJobKey = nil
    }

    private func cancelPrefetchJobs(except key: String?) {
        for (jobKey, job) in jobs where job.isPrefetch && jobKey != key {
            job.task.cancel()
            jobs.removeValue(forKey: jobKey)
        }
    }

    private func scheduleDecode(
        item: ImageItem,
        key: String,
        task: DecodeTask,
        maxDimension: Int,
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

            let result = Result {
                try DecodePipeline.decode(
                    url: item.url,
                    isCancelled: { task.isCancelled },
                    maxDimension: maxDimension
                )
            }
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

        switch result {
        case .success(let loaded):
            onDecoded?(loaded, item, key, !job.isPrefetch)
        case .failure(let error):
            if !Self.isCancellation(error) {
                NSLog("[HDRViewer] decode failed \(item.displayPath): \(error.localizedDescription)")
                onFailure?(item, error)
            }
        }

        job.callbacks.forEach { $0(result) }
    }

    private func assertMainThread() {
        dispatchPrecondition(condition: .onQueue(.main))
    }

    private static func isCancellation(_ error: Error) -> Bool {
        if case ImageLoadError.cancelled = error { return true }
        if case JXLDecodeError.cancelled = error { return true }
        return false
    }
}
