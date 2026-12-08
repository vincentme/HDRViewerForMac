import AppKit

/// 图像加载编排：缓存命中、解码去抖、Quick Look 预览、邻图预取和取消。
///
/// 只负责调度与结果回调，不直接碰视图；`MainViewController` 在这里注册
/// display / loading / failure / preview 回调，并负责胶片条、网格、底图和
/// inspector 的同步。
final class DecodeCoordinator {
    /// 第三个参数为 true 表示这是大图首帧代理；1:1 时会再请求全尺寸。
    var onDisplay: ((ImageItem, LoadedImage, Bool) -> Void)?
    var onFailure: ((ImageItem, Error) -> Void)?
    var onLoading: ((ImageItem) -> Void)?
    var onPreview: ((NSImage?) -> Void)?
    /// 邻图预取解码完成（主线程）；交给 SDR→HDR 控制器后台生成。
    var onPrefetched: ((ImageItem, LoadedImage) -> Void)?

    private let loader: ImageLoader
    private let previewProvider: PreviewProvider

    private var loadWorkItem: DispatchWorkItem?
    private var loadingWorkItem: DispatchWorkItem?
    private var requestToken: UInt64 = 0
    private var previewToken: UInt64 = 0
    private var lastRequestedItem: ImageItem?
    private var prefetchDirection = 1
    private var currentImages: [ImageItem] = []
    private var currentIsPreview = false
    private var fullRequestInFlight = false

    private(set) var currentItem: ImageItem?

    init(
        loader: ImageLoader = ImageLoader(),
        previewProvider: PreviewProvider = PreviewProvider()
    ) {
        self.loader = loader
        self.previewProvider = previewProvider
        loader.onPrefetched = { [weak self] item, loaded in
            self?.onPrefetched?(item, loaded)
        }
    }

    /// 选中一张图并开始加载；调用方负责视图选中与底图。
    func begin(item: ImageItem, images: [ImageItem]) {
        currentItem = item
        currentImages = images
        currentIsPreview = false
        fullRequestInFlight = false
        load(item)
    }

    /// 改名/移动后只更新身份，不重新解码。
    func updateCurrentItem(_ item: ImageItem, images: [ImageItem]) {
        currentItem = item
        currentImages = images
    }

    /// 重新解码当前图（自融合 / 解码尺寸设置变化）。
    func reloadCurrent() {
        guard let item = currentItem else { return }
        load(item)
    }

    /// 清空当前图：取消解码、预取、预览和所有排队回调。
    func clear() {
        requestToken &+= 1
        previewToken &+= 1
        loadWorkItem?.cancel()
        loadingWorkItem?.cancel()
        loader.cancelAllRequests()
        currentItem = nil
        currentImages = []
        currentIsPreview = false
        fullRequestInFlight = false
        onPreview?(nil)
    }

    func cancelPrefetch() {
        loader.cancelPrefetch()
    }

    /// 全局 SDR→HDR 开关从关变开时，用当前方向重新跑邻图预取；
    /// 已解码的邻图会通过 onPrefetched 触发后台 gain map。
    func prefetchNeighbors() {
        guard let item = currentItem else { return }
        prefetchAround(item)
    }

    /// 幻灯片：按播放顺序预热后续图片。解码完成会走 onPrefetched，
    /// 进而触发 AI HDR gain map 预取。内存压力下自动放弃。
    /// 幻灯片是用户显式操作，这里不受普通「图片预取」开关影响。
    func prewarm(items: [ImageItem]) {
        guard !items.isEmpty,
              !MemoryPressureMonitor.shared.shouldPausePrefetch
        else { return }
        loader.prefetch(items: items, keeping: currentItem, force: true)
    }

    /// 只读探测下一张是否已完成解码（全尺寸或预览缓存）。
    func cachedImage(for item: ImageItem) -> LoadedImage? {
        loader.cachedImage(for: item)
    }

    func applyMemoryBudget() {
        loader.applyMemoryBudget()
        previewProvider.applyMemoryBudget()
    }

    func trimMemoryCache(level: MemoryPressureLevel, keeping item: ImageItem?) {
        loader.trimMemoryCache(level: level, keeping: item)
    }

    // MARK: - 解码

    private func load(_ item: ImageItem) {
        requestToken &+= 1
        let token = requestToken
        currentIsPreview = false
        fullRequestInFlight = false
        loadWorkItem?.cancel()
        loadingWorkItem?.cancel()
        // 换图后旧预览回调立即失效，不能等 150ms 的加载态；旧 Quick Look
        // 覆盖层也要先隐藏，避免大图代理解码期间还盖着上一张 JXL 的缩略图。
        previewToken &+= 1
        onPreview?(nil)
        updatePrefetchDirection(for: item)

        // 内存/预取已就绪时直接出图，不显示「正在解码」。
        if let loaded = loader.takeImmediate(item: item) {
            currentIsPreview = false
            fullRequestInFlight = false
            onDisplay?(item, loaded, false)
            prefetchAround(item)
            return
        }

        let usesProxy = loader.shouldUseProxy(for: item)
        if usesProxy, let preview = loader.takePreview(item: item) {
            let isProxy = preview.metadata.proxyFactor > 1
            currentIsPreview = isProxy
            fullRequestInFlight = false
            onDisplay?(item, preview, isProxy)
            prefetchAround(item)
            return
        }

        // 大图先按长边 ≤4096 的代理出首帧；全尺寸等 1:1 再请求，避免一上来就吃满内存。
        if usesProxy {
            loadPreview(item, token: token)
            return
        }

        // 慢格式（JXL/RAW）立即请求 Quick Look 预览，尽快替换上一张画面；
        // 其它格式 requestPreview 是空操作。
        requestPreview(for: item)

        // 小图通常 0.2 秒内解完；延迟显示加载态，避免每次切换都闪一下。
        let loadingItem = DispatchWorkItem { [weak self] in
            guard let self, self.requestToken == token else { return }
            self.onLoading?(item)
        }
        loadingWorkItem = loadingItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: loadingItem)

        // 连按方向键时只解码最后选中的那张，避免多张大图并发解码。
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.requestToken == token else { return }
            NSLog("[HDRViewer] decode \(item.url.path)")

            self.loader.loadFull(item: item) { [weak self] result in
                guard let self, self.requestToken == token else { return }
                self.loadingWorkItem?.cancel()
                // 全图结果到达后作废还在路上的预览回调。
                self.previewToken &+= 1

                switch result {
                case .success(let loaded):
                    self.currentIsPreview = false
                    self.fullRequestInFlight = false
                    self.onDisplay?(item, loaded, false)
                case .failure(let error):
                    if case ImageLoadError.cancelled = error { return }
                    self.onFailure?(item, error)
                }
            }

            // 不等当前图解码完成，立刻开始预读邻图，和用户解码并行。
            self.prefetchAround(item)
        }
        loadWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: workItem)
    }

    private func loadPreview(_ item: ImageItem, token: UInt64) {
        let loadingItem = DispatchWorkItem { [weak self] in
            guard let self, self.requestToken == token else { return }
            self.onLoading?(item)
        }
        loadingWorkItem = loadingItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: loadingItem)

        // 代理解码很快，给一个极短去抖；连续翻图时仍只保留最后一张。
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.requestToken == token else { return }
            NSLog("[HDRViewer] decode preview \(item.url.path)")

            self.loader.loadPreview(item: item) { [weak self] result in
                guard let self, self.requestToken == token else { return }
                self.loadingWorkItem?.cancel()
                switch result {
                case .success(let loaded):
                    // Ultra HDR 等解码器会忽略 maxDimension；用实际 proxyFactor
                    // 判断是否真的拿到了低分辨率图，避免 1:1 时重复解一遍全尺寸。
                    let isProxy = loaded.metadata.proxyFactor > 1
                    self.currentIsPreview = isProxy
                    self.fullRequestInFlight = false
                    self.onDisplay?(item, loaded, isProxy)
                case .failure(let error):
                    if case ImageLoadError.cancelled = error { return }
                    self.onFailure?(item, error)
                }
            }
            self.prefetchAround(item)
        }
        loadWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03, execute: workItem)
    }

    /// 用户选择 1:1 或滚轮放大到 100% 时，把代理替换成全尺寸纹理。
    func requestFullResolution() {
        guard currentIsPreview,
              !fullRequestInFlight,
              let item = currentItem
        else { return }

        fullRequestInFlight = true
        requestToken &+= 1
        let token = requestToken
        loadingWorkItem?.cancel()

        NSLog("[HDRViewer] upgrade full \(item.url.path)")
        loader.loadFull(item: item) { [weak self] result in
            guard let self, self.requestToken == token else { return }
            self.fullRequestInFlight = false

            switch result {
            case .success(let loaded):
                self.currentIsPreview = false
                self.onDisplay?(item, loaded, false)
            case .failure(let error):
                if case ImageLoadError.cancelled = error { return }
                NSLog("[HDRViewer] full decode failed \(item.displayPath): \(error.localizedDescription)")
                // 保留已显示的代理，不因为全尺寸失败把画面清空。
            }
        }
        prefetchAround(item)
    }

    /// JXL/RAW 解码慢，先显示 Quick Look 预览，避免切换时干等。
    private func requestPreview(for item: ImageItem) {
        previewToken &+= 1
        let token = previewToken

        onPreview?(nil)
        guard loader.supportsQuickPreview(for: item) else { return }

        previewProvider.preview(for: item, maxPixelSize: 1600) { [weak self] image in
            guard let self, self.previewToken == token else { return }
            self.onPreview?(image)
        }
    }

    // MARK: - 预取

    /// 预读移动方向上的 3 张，再带一张反方向；不再等待 250ms，立即开始。
    private func prefetchAround(_ item: ImageItem) {
        let items = currentImages
        guard let index = items.firstIndex(where: { $0.isSameFile(as: item) }) else { return }

        let ahead = 3
        var neighbors: [ImageItem] = []
        if prefetchDirection < 0 {
            for offset in 1...ahead where index - offset >= 0 {
                neighbors.append(items[index - offset])
            }
            if index + 1 < items.count { neighbors.append(items[index + 1]) }
        } else {
            for offset in 1...ahead where index + offset < items.count {
                neighbors.append(items[index + offset])
            }
            if index - 1 >= 0 { neighbors.append(items[index - 1]) }
        }
        guard !neighbors.isEmpty else { return }

        loader.prefetch(items: neighbors, keeping: item)
    }

    /// 记录本次移动方向，预取时优先解移动方向上的邻图。
    private func updatePrefetchDirection(for item: ImageItem) {
        defer { lastRequestedItem = item }
        guard let previous = lastRequestedItem, !previous.isSameFile(as: item) else { return }

        guard let oldIndex = currentImages.firstIndex(where: { $0.isSameFile(as: previous) }),
              let newIndex = currentImages.firstIndex(where: { $0.isSameFile(as: item) })
        else { return }
        prefetchDirection = newIndex >= oldIndex ? 1 : -1
    }
}
