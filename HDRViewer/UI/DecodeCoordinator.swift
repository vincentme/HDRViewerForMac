import AppKit

/// 图像加载编排：缓存命中、解码去抖、Quick Look 预览、邻图预取和取消。
///
/// 只负责调度与结果回调，不直接碰视图；`MainViewController` 在这里注册
/// display / loading / failure / preview 回调，并负责胶片条、网格、底图和
/// inspector 的同步。
final class DecodeCoordinator {
    var onDisplay: ((ImageItem, LoadedImage) -> Void)?
    var onFailure: ((ImageItem, Error) -> Void)?
    var onLoading: ((ImageItem) -> Void)?
    var onPreview: ((NSImage?) -> Void)?

    private let loader: ImageLoader
    private let previewProvider: PreviewProvider

    private var loadWorkItem: DispatchWorkItem?
    private var loadingWorkItem: DispatchWorkItem?
    private var requestToken: UInt64 = 0
    private var previewToken: UInt64 = 0
    private var lastRequestedItem: ImageItem?
    private var prefetchDirection = 1
    private var currentImages: [ImageItem] = []

    private(set) var currentItem: ImageItem?

    init(
        loader: ImageLoader = ImageLoader(),
        previewProvider: PreviewProvider = PreviewProvider()
    ) {
        self.loader = loader
        self.previewProvider = previewProvider
    }

    /// 选中一张图并开始加载；调用方负责视图选中与底图。
    func begin(item: ImageItem, images: [ImageItem]) {
        currentItem = item
        currentImages = images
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
        onPreview?(nil)
    }

    func cancelPrefetch() {
        loader.cancelPrefetch()
    }

    func applyMemoryBudget() {
        loader.applyMemoryBudget()
    }

    // MARK: - 解码

    private func load(_ item: ImageItem) {
        requestToken &+= 1
        let token = requestToken
        loadWorkItem?.cancel()
        loadingWorkItem?.cancel()
        // 换图后旧预览回调立即失效，不能等 150ms 的加载态。
        previewToken &+= 1
        updatePrefetchDirection(for: item)

        // 内存/预取已就绪时直接出图，不显示「正在解码」。
        if let loaded = loader.takeImmediate(item: item) {
            onDisplay?(item, loaded)
            prefetchAround(item)
            return
        }

        // 小图通常 0.2 秒内解完；延迟显示加载态，避免每次切换都闪一下。
        let loadingItem = DispatchWorkItem { [weak self] in
            guard let self, self.requestToken == token else { return }
            self.onLoading?(item)
            self.requestPreview(for: item)
        }
        loadingWorkItem = loadingItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: loadingItem)

        // 连按方向键时只解码最后选中的那张，避免多张大图并发解码。
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.requestToken == token else { return }
            NSLog("[HDRViewer] decode \(item.url.path)")

            self.loader.load(item: item) { [weak self] result in
                guard let self, self.requestToken == token else { return }
                self.loadingWorkItem?.cancel()
                // 全图结果到达后作废还在路上的预览回调。
                self.previewToken &+= 1

                switch result {
                case .success(let loaded):
                    self.onDisplay?(item, loaded)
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

    /// JXL 解码要 1 秒以上，先显示 Quick Look 预览，避免切换时干等。
    private func requestPreview(for item: ImageItem) {
        previewToken &+= 1
        let token = previewToken

        onPreview?(nil)
        guard item.url.pathExtension.lowercased() == "jxl" else { return }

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
