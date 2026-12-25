import AppKit
import UniformTypeIdentifiers

final class MainViewController: NSViewController {
    private let browserViewController = BrowserViewController()
    private let metadataPanel = MetadataPanelViewController()
    private let imageViewController = ImageViewController()
    /// 胶片条和网格共享同一份缩略图缓存，避免两套 256MB 内存缓存。
    private let thumbnailProvider = ThumbnailProvider()
    private lazy var filmstripViewController = FilmstripViewController(
        thumbnailProvider: thumbnailProvider
    )
    private lazy var gridViewController = GridViewController(
        thumbnailProvider: thumbnailProvider
    )
    private let scanner = FolderScanner()
    private let scanIndexStore = ScanIndexStore.shared
    private let decode = DecodeCoordinator()
    private let sdrToHDR = SDRToHDRController()
    private let adjustmentStore = AdjustmentStore.shared
    private let recentFolders = RecentFoldersStore.shared
    private let folderWatcher = FolderWatcher()
    private var sidebarSplitItem: NSSplitViewItem?
    private var inspectorSplitItem: NSSplitViewItem?
    private var splitViewController: MainSplitViewController?
    private var lastExpandedSidebarWidth: CGFloat = 300
    private var sidebarDragStartPosition: CGFloat = 0
    /// 侧栏 wrapper 的显式宽度约束。
    ///
    /// 只调用 `setPosition(_:ofDividerAt:)` 时，`NSSplitViewItem` 会在下一帧
    /// 布局里按自己的内部规则重算宽度，用户拖出来的宽度会被回弹；
    /// 用一个 999 优先级的约束把宽度钉住才能留住拖动结果。
    private var sidebarWidthConstraint: NSLayoutConstraint?
    /// 防止同步约束时又触发分隔线回调，形成递归。
    private var isUpdatingSidebarWidthConstraint = false
    private var isSidebarEdgeDragging = false
    private lazy var sidebarEdgeHandle: SidebarEdgeHandleView = {
        let handle = SidebarEdgeHandleView()
        handle.translatesAutoresizingMaskIntoConstraints = false
        handle.isHidden = true
        handle.onBeginDrag = { [weak self] in self?.beginSidebarEdgeDrag() }
        handle.onDrag = { [weak self] delta in self?.dragSidebar(by: delta) }
        handle.onEndDrag = { [weak self] in self?.endSidebarEdgeDrag() }
        return handle
    }()
    private var lastExpandedInspectorWidth: CGFloat = 300
    private var inspectorDragStartWidth: CGFloat = 0
    private var isInspectorEdgeDragging = false
    /// 信息面板折叠后留在窗口右缘的命中带，与目录栏左缘手柄对称。
    private lazy var inspectorEdgeHandle: SidebarEdgeHandleView = {
        let handle = SidebarEdgeHandleView()
        handle.translatesAutoresizingMaskIntoConstraints = false
        handle.isHidden = true
        handle.onBeginDrag = { [weak self] in self?.beginInspectorEdgeDrag() }
        handle.onDrag = { [weak self] delta in self?.dragInspector(by: delta) }
        handle.onEndDrag = { [weak self] in self?.endInspectorEdgeDrag() }
        return handle
    }()
    private let folderMemory = FolderMemory.shared
    private var currentFolderURL: URL?
    private var currentFolderItems: [ImageItem] = []
    private var currentFolderDisplayName: String? {
        didSet {
            if oldValue != currentFolderDisplayName {
                onFolderNameChange?(currentFolderDisplayName)
            }
        }
    }
    private var currentFolderEmptyHint = ""
    /// 切换目录时先让网格算好排序，暂不把中间顺序同步给胶片条。
    private var isApplyingFolderChange = false
    /// Finder / 命令行打开单张图时，等扫描完成后再选中这张，而不是回到目录记忆。
    private var pendingOpenImageURL: URL?
    /// 当前显示的图片由解码编排器持有，视图层只读。
    private var currentImage: ImageItem? { decode.currentItem }
    /// 当前画面是否只是大图代理；1:1 或放大到 100% 时升级全尺寸。
    private var currentImageIsProxy = false
    private var lastDisplayedItem: ImageItem?
    private var currentLoadedImage: LoadedImage?
    private var slideshowPlaylist: SlideshowPlaylist?
    private var slideshowTimer: Timer?
    private var slideshowReadinessTimer: Timer?
    private var slideshowReadinessDeadline: TimeInterval?
    private var isWaitingForSlideshowCache = false
    private var slideshowPaused = false
    private var isAdvancingSlideshow = false
    /// RAW 高光余量滑杆连续拖动时的重解码去抖。
    private var rawEDRReloadWorkItem: DispatchWorkItem?
    var isSlideshowActive: Bool { slideshowPlaylist != nil }
    var isSlideshowPaused: Bool { slideshowPaused }
    /// 菜单/工具栏校验热路径：只查计数，不构造整个子树的图片列表。
    var canStartSlideshow: Bool {
        if isSlideshowActive { return true }
        guard SlideshowPreferences.includeSubfolders else { return !currentFolderItems.isEmpty }
        guard let folder = currentFolderURL else { return false }
        return browserViewController.hasImagesInSubtree(of: folder)
    }
    var canRotateImage: Bool { currentImage != nil }
    /// 网格里当前选中的图片（单选时就是那一张；多选时含全部）。
    var gridSelectedItems: [ImageItem] { gridViewController.selectedItems }
    /// 菜单项可用性：网格多选时按选中张数判断，否则看当前图。
    var canDeleteCurrentImage: Bool {
        viewMode == .grid ? !gridSelectedItems.isEmpty : currentImage != nil
    }
    var onSlideshowStateChange: (() -> Void)?
    /// 幻灯片设置要求进入沉浸模式时由窗口层负责全屏 + 禅模式。
    var onRequestImmersiveMode: (() -> Void)?
    /// 当前目录名变化时通知窗口层更新标题（窗口菜单里区分多个窗口）。
    var onFolderNameChange: ((String?) -> Void)?
    /// 开始 / 停止幻灯片时由窗口层记录、恢复播放前的窗口状态。
    var onSlideshowStarted: (() -> Void)?
    var onSlideshowStopped: (() -> Void)?
    private lazy var contentContainer = ContentContainerViewController(
        imageViewController: imageViewController,
        filmstripViewController: filmstripViewController,
        gridViewController: gridViewController
    )

    /// 网格 / 单张模式；持久化在 ViewPreferences。
    private(set) var viewMode: ViewPreferences.ViewMode = .loupe

    /// 缩放适配变化后回调（菜单 / 工具栏分段控件 / 快捷键统一走 setZoomMode），
    /// 工具栏分段控件用它同步选中段。
    var onZoomModeChange: ((ViewPreferences.ZoomMode) -> Void)?
    /// 视图模式变化后回调，工具栏按钮与缩放簇可用状态同步更新。
    var onViewModeChange: ((ViewPreferences.ViewMode) -> Void)?
    /// 胶片条可见性变化后回调，工具栏开关按钮同步图标与可用状态。
    var onFilmstripStateChange: (() -> Void)?

    /// 工具栏右侧的状态文字（张数 / 临时提示）。
    private let statusLabel = NSTextField(labelWithString: "")
    /// 窗口最底层的模糊图像；侧栏/检查器/工具栏的玻璃采样它。
    private let backdropView = ImageBackdropView()
    private var backdropToken: UInt64 = 0

    private var scanTask: ScanTask?
    private var scanGeneration: UInt64 = 0
    private var isScanning = false
    /// 同一会话内来回切目录时直接复用最近扫描结果；外部变更由 FSEvents
    /// 更新，超过 TTL 的缓存重新扫描，避免长时间未监听目录的陈旧列表。
    private struct CachedScan {
        let result: ScanResult
        let createdAt: Date
    }
    private var cachedScans: [String: CachedScan] = [:]
    private var cachedScanOrder: [String] = []
    private let cachedScanLimit = 4
    private let cachedScanTTL: TimeInterval = 30
    private var pendingRescan = false
    private var lastSkippedCount = 0
    /// 上次真正应用到 UI 的扫描结果指纹；一致时跳过整树与网格重建。
    private var appliedScanFingerprint: UInt64?
    private var appliedScanRoot: URL?
    private var statusResetWorkItem: DispatchWorkItem?
    private var memoryPressureToken: Int?
    private var rootURL: URL?
    /// 当前缩放百分比（renderer draw 时回传）；未加载图像时不上屏。
    private var zoomPercent: Int = 100
    private(set) var showsDebugInfo = UserDefaults.standard.object(forKey: "HDRViewer.showHUD") as? Bool ?? false

    override func loadView() {
        let root = ThemedBackgroundView()
        root.onAppearanceChange = { [weak self] in
            self?.imageViewController.refreshThemeAppearance()
        }
        root.onDropURLs = { [weak self] urls in
            self?.handleDroppedURLs(urls)
        }
        view = root
        view.wantsLayer = true
        buildUI()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        // 侧栏折叠后分隔线几乎不可见，用户容易陷入「左栏消失且打不开」；
        // 启动时强制展开，需要隐藏时用「查看 → 隐藏目录栏」。
        if sidebarSplitItem?.isCollapsed == true {
            sidebarSplitItem?.isCollapsed = false
        }
        // split autosave 会记住上次退出时的折叠状态；信息面板以显式偏好为准，
        // 避免在禅模式下退出后下次启动右栏消失。
        if let inspector = inspectorSplitItem {
            inspector.isCollapsed = UserDefaults.standard.bool(forKey: "HDRViewer.MetadataHidden")
        }
        updateSidebarEdgeHandle()
        updateInspectorEdgeHandle()
        if !isSidebarCollapsed {
            pinSidebarWidth(browserViewController.view.frame.width)
        }
        filmstripViewController.setSort(
            key: gridViewController.currentSortKey,
            ascending: gridViewController.currentSortAscending
        )
        filmstripViewController.setSortControlsVisible(viewMode == .loupe)
        focusNavigationView()
    }

    /// 键盘导航跟随当前模式：网格里交给网格，单张时交给目录树。
    private func focusNavigationView() {
        if viewMode == .grid, !currentFolderItems.isEmpty {
            gridViewController.focus()
        } else {
            browserViewController.focus()
        }
    }

    private func buildUI() {
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        statusLabel.alignment = .right
        statusLabel.lineBreakMode = .byTruncatingHead
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        statusLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true

        // 左：全高目录树；中：预览 + 胶片条；右：信息 inspector。
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: browserViewController)
        sidebarItem.minimumThickness = 220
        sidebarItem.maximumThickness = 360
        sidebarItem.canCollapse = true
        sidebarItem.allowsFullHeightLayout = true
        // 侧栏抵抗被拉伸；窗口变宽时多余空间给内容区。
        // 注意：这个优先级只影响「窗口尺寸变化」的分配，不影响分隔线拖动——
        // 拖动由 MainSplitViewController 的 constrainSplitPosition + 宽度约束处理。
        sidebarItem.holdingPriority = .defaultHigh

        let contentItem = NSSplitViewItem(viewController: contentContainer)
        contentItem.minimumThickness = 420
        contentItem.holdingPriority = .defaultLow

        let inspectorItem = NSSplitViewItem(inspectorWithViewController: metadataPanel)
        inspectorItem.minimumThickness = 260
        inspectorItem.maximumThickness = 360
        inspectorItem.canCollapse = true
        inspectorItem.holdingPriority = .defaultLow
        // 沿用旧「信息面板隐藏」键，升级后状态不丢。
        inspectorItem.isCollapsed = UserDefaults.standard.bool(forKey: "HDRViewer.MetadataHidden")

        let splitViewController = MainSplitViewController()
        splitViewController.splitView.isVertical = true
        splitViewController.splitView.dividerStyle = .thin
        // 结构从两栏变成三栏，换一个 autosave 键，避免恢复旧宽度；
        // v3 同时把默认侧栏宽度收窄到约 220pt。
        splitViewController.splitView.autosaveName = "HDRViewer.MainSplit.v3"
        splitViewController.sidebarThicknessRange = 220...360
        splitViewController.onSidebarDividerMoved = { [weak self] width in
            self?.sidebarDidResize(to: width)
        }
        splitViewController.addSplitViewItem(sidebarItem)
        splitViewController.addSplitViewItem(contentItem)
        splitViewController.addSplitViewItem(inspectorItem)
        sidebarSplitItem = sidebarItem
        self.inspectorSplitItem = inspectorItem
        self.splitViewController = splitViewController

        addChild(splitViewController)
        let splitView = splitViewController.view
        splitView.translatesAutoresizingMaskIntoConstraints = false
        // 底图先加，split view 与命中带叠在它上面。
        backdropView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(backdropView)
        view.addSubview(splitView)
        // 折叠后左缘的可拖动命中带，必须叠在 split view 之上才能收到事件。
        view.addSubview(sidebarEdgeHandle)
        // 信息面板折叠后，右缘同样留一条命中带。
        view.addSubview(inspectorEdgeHandle)

        NSLayoutConstraint.activate([
            // 底图从工具栏下方开始，避免深色图像把浅色工具栏压暗。
            backdropView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            backdropView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backdropView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            backdropView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            splitView.topAnchor.constraint(equalTo: view.topAnchor),
            splitView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            splitView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            splitView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            sidebarEdgeHandle.topAnchor.constraint(equalTo: splitView.topAnchor),
            sidebarEdgeHandle.bottomAnchor.constraint(equalTo: splitView.bottomAnchor),
            sidebarEdgeHandle.leadingAnchor.constraint(equalTo: splitView.leadingAnchor),
            sidebarEdgeHandle.widthAnchor.constraint(equalToConstant: SidebarEdgeHandleView.width),

            inspectorEdgeHandle.topAnchor.constraint(equalTo: splitView.topAnchor),
            inspectorEdgeHandle.bottomAnchor.constraint(equalTo: splitView.bottomAnchor),
            inspectorEdgeHandle.trailingAnchor.constraint(equalTo: splitView.trailingAnchor),
            inspectorEdgeHandle.widthAnchor.constraint(equalToConstant: SidebarEdgeHandleView.width)
        ])

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(splitViewDidResizeSubviews(_:)),
            name: NSSplitView.didResizeSubviewsNotification,
            object: splitViewController.splitView
        )

        browserViewController.onSelectFolder = { [weak self] url, images, total in
            self?.folderDidChange(url, images: images, descendantCount: total)
        }
        filmstripViewController.onSelectImage = { [weak self] item in
            guard let self else { return }
            self.showImage(item)
            // 点击缩略图后 AppKit 会把焦点给 NSCollectionView；延后一帧交回
            // 当前模式的导航视图（网格或目录树）。
            DispatchQueue.main.async { [weak self] in
                self?.focusNavigationView()
            }
        }
        filmstripViewController.onRefreshWhileHidden = { [weak self] in
            self?.configureFilmstripFromCurrentState()
        }
        gridViewController.onSelectImage = { [weak self] item in
            self?.showImage(item)
        }
        gridViewController.onOpenImage = { [weak self] item in
            guard let self else { return }
            self.showImage(item)
            self.setViewMode(.loupe)
        }
        gridViewController.onOrderedImagesChange = { [weak self] ordered in
            self?.gridOrderDidChange(ordered)
        }
        gridViewController.onSortChange = { [weak self] key, ascending in
            self?.filmstripViewController.setSort(key: key, ascending: ascending)
        }
        filmstripViewController.onSortChanged = { [weak self] key, ascending in
            self?.gridViewController.setSort(key: key, ascending: ascending)
        }
        browserViewController.onNavigateImage = { [weak self] offset in
            guard let self, self.browserViewController.selectedFolderHasImages else { return false }
            self.filmstripViewController.selectRelative(offset: offset)
            return true
        }
        browserViewController.onToggleViewMode = { [weak self] in
            guard let self, !self.returnToFitIfNeeded() else { return }
            self.toggleViewMode()
        }
        filmstripViewController.onTogglePlayback = { [weak self] in
            self?.imageViewController.togglePlayback()
        }
        filmstripViewController.onPreviousFrame = { [weak self] in
            self?.imageViewController.stepFrame(by: -1)
        }
        filmstripViewController.onNextFrame = { [weak self] in
            self?.imageViewController.stepFrame(by: 1)
        }
        // 键盘导航先统一交给目录树；点击图像时把焦点还回当前模式的导航视图。
        imageViewController.onActivate = { [weak self] in
            self?.focusNavigationView()
        }
        browserViewController.onTogglePlayback = { [weak self] in
            self?.imageViewController.togglePlayback()
        }
        browserViewController.onPreviousFrame = { [weak self] in
            self?.imageViewController.stepFrame(by: -1)
        }
        browserViewController.onNextFrame = { [weak self] in
            self?.imageViewController.stepFrame(by: 1)
        }
        folderWatcher.onChange = { [weak self] change in
            self?.handleFolderChange(change)
        }
        contentContainer.onLayoutChange = { [weak self] in
            self?.onFilmstripStateChange?()
        }
        imageViewController.onZoomPercentChange = { [weak self] percent in
            self?.zoomPercent = percent
            guard let self else { return }
            self.updateInspectorZoom()
            self.updateStatus()
            // 适应窗口时若代理被上采样，percent 也可能 ≥100；只有用户确实
            // 手动放大过（zoom ≠ 模式锚点）才升级，避免大屏上一出图就解全尺寸。
            if percent >= 100, self.imageViewController.isImageZoomed {
                self.decode.requestFullResolution()
            }
        }
        imageViewController.onDoubleClickImage = { [weak self] anchor in
            self?.toggleFitActual(persist: true, anchor: anchor)
        }
        imageViewController.onContextMenu = { [weak self] _ in
            guard let self, let item = self.currentImage else { return nil }
            return self.imageContextMenu(for: item)
        }
        imageViewController.onSlideshowPrevious = { [weak self] in
            self?.slideshowStep(-1)
        }
        imageViewController.onSlideshowNext = { [weak self] in
            self?.slideshowStep(1)
        }
        imageViewController.onSlideshowTogglePause = { [weak self] in
            self?.toggleSlideshowPause()
        }
        imageViewController.onSlideshowStop = { [weak self] in
            self?.stopSlideshow()
        }
        filmstripViewController.onContextMenu = { [weak self] item, _ in
            self?.imageContextMenu(for: item)
        }
        gridViewController.onContextMenu = { [weak self] item, _ in
            self?.imageContextMenu(for: item)
        }
        let rotationProvider: (ImageItem) -> Int = { [weak self] item in
            self?.adjustmentStore.rotation(for: item) ?? 0
        }
        filmstripViewController.rotationProvider = rotationProvider
        gridViewController.rotationProvider = rotationProvider
        metadataPanel.onSDRToHDRToggle = { [weak self] enabled in
            self?.setSDRToHDREnabled(enabled)
        }
        metadataPanel.onSDRToHDRStrength = { [weak self] strength in
            self?.setSDRToHDRStrength(strength)
        }
        metadataPanel.onRawEDRChange = { [weak self] amount in
            self?.setRawExtendedDynamicRangeAmount(amount)
        }
        metadataPanel.onImageAdjustmentsChange = { [weak self] adjustments in
            guard let self else { return }
            self.imageViewController.setAdjustments(adjustments)
            if let item = self.currentImage {
                self.adjustmentStore.set(adjustments, for: item)
            }
        }
        sdrToHDR.onGainMap = { [weak self] gainMap in
            guard let self else { return }
            self.imageViewController.applySDRToHDR(
                gainMap,
                strength: self.sdrToHDR.strength
            )
            self.updateSDRToHDRControl()
        }
        sdrToHDR.onClear = { [weak self] in
            self?.imageViewController.clearSDRToHDR()
        }
        sdrToHDR.onStateChange = { [weak self] _ in
            self?.updateSDRToHDRControl()
        }
        decode.onPrefetched = { [weak self] item, loaded in
            guard let self else { return }
            self.sdrToHDR.prefetch(
                loaded: loaded,
                item: item,
                force: self.isSlideshowActive
            )
        }
        memoryPressureToken = MemoryPressureMonitor.shared.addObserver { [weak self] level in
            guard let self else { return }
            // 缓存裁剪不依赖“自动暂停预取”开关；先保护当前图，再处理预取策略。
            self.decode.trimMemoryCache(level: level, keeping: self.currentImage)
            // 缩略图内存缓存按需重建，压力下先整体释放；磁盘缓存保留。
            if level != .normal {
                self.thumbnailProvider.trimMemoryCache()
            }
            if level == .critical {
                self.sdrToHDR.cancelPrefetch(trimCache: true)
            }

            guard PrefetchPreferences.autoPauseOnMemoryPressure else { return }
            switch level {
            case .warning, .critical:
                self.decode.cancelPrefetch()
                self.sdrToHDR.cancelPrefetch(trimCache: level == .critical)
                self.showTransientStatus(
                    level == .critical
                        ? L10n.t("内存压力严重：已暂停预取并释放缓存", "Critical memory pressure: prefetch paused and cache trimmed")
                        : L10n.t("内存压力：已暂停预取", "Memory pressure: prefetch paused")
                )
            case .normal:
                self.decode.prefetchNeighbors()
            }
        }
        MemoryPressureMonitor.shared.start()
        decode.onDisplay = { [weak self] item, loaded, isPreview in
            guard let self else { return }
            let isUpgrade = !isPreview
                && self.currentImageIsProxy
                && self.lastDisplayedItem?.isSameFile(as: item) == true
            let restoredAdjustments = isUpgrade
                ? self.imageViewController.adjustments
                : self.adjustmentStore.adjustments(for: item)
            self.currentImageIsProxy = isPreview
            self.lastDisplayedItem = item
            self.currentLoadedImage = loaded
            let slideTransition: SlideshowTransition? = {
                guard !isUpgrade,
                      let playlist = self.slideshowPlaylist,
                      let current = playlist.current,
                      current.isSameFile(as: item)
                else { return nil }
                return SlideshowPreferences.transition
            }()
            self.imageViewController.display(
                loaded,
                fileName: item.displayPath,
                resetView: !isUpgrade,
                resetAdjustments: !isUpgrade,
                transition: slideTransition,
                rotationQuarterTurns: self.adjustmentStore.rotation(for: item)
            )
            if !isUpgrade, restoredAdjustments != .identity {
                self.imageViewController.setAdjustments(restoredAdjustments)
            }
            self.metadataPanel.update(
                fileName: item.displayPath,
                metadata: loaded.metadata,
                fileURL: item.url,
                fileSize: item.fileSize,
                modificationDate: item.modificationDate
            )
            self.metadataPanel.updateAdjustments(self.imageViewController.adjustments)
            self.updateRawEDRControl(loaded: loaded, item: item)
            self.sdrToHDR.prepare(loaded: loaded, item: item)
            self.updateSDRToHDRControl()
            self.updateInspectorZoom()
            if !isUpgrade {
                self.slideshowDidDisplay(item)
            }
            // 如果偏好就是 1:1，代理出图后立即补全尺寸。
            if isPreview, self.imageViewController.currentZoomMode == .actual {
                self.decode.requestFullResolution()
            }
        }
        decode.onFailure = { [weak self] item, error in
            guard let self else { return }
            self.sdrToHDR.clear()
            self.currentLoadedImage = nil
            self.metadataPanel.clear()
            self.imageViewController.showMessage(
                L10n.t(
                    "无法解码 \(item.displayPath)：\(error.localizedDescription)",
                    "Could not decode \(item.displayPath): \(error.localizedDescription)"
                ),
                retry: { [weak self] in
                    self?.decode.reloadCurrent()
                }
            )
            self.slideshowDidFail(item)
        }
        decode.onLoading = { [weak self] item in
            guard let self else { return }
            // 幻灯片转场依赖旧纹理；普通换图清掉旧帧，避免慢解码期间一直显示上一张。
            self.imageViewController.showLoading(
                fileName: item.displayPath,
                clearingStaleFrame: self.slideshowPlaylist == nil
            )
        }
        decode.onPreview = { [weak self] image in
            self?.imageViewController.showPreview(image)
        }
        imageViewController.setDebugInfoVisible(showsDebugInfo)
        imageViewController.onInspectorStatsChanged = { [weak self] histogram, headroom in
            self?.metadataPanel.updateStats(histogram: histogram, headroom: headroom)
        }
        imageViewController.setZoomMode(ViewPreferences.zoomMode)
        imageViewController.applyBackground(ViewPreferences.background)
        imageViewController.clear()
        contentContainer.setFilmstripAvailable(false)

        viewMode = ViewPreferences.viewMode
        contentContainer.setViewMode(viewMode)
        onViewModeChange?(viewMode)
    }

    deinit {
        slideshowTimer?.invalidate()
        slideshowReadinessTimer?.invalidate()
        folderWatcher.stop()
        folderMemory.flush()
        if let memoryPressureToken {
            MemoryPressureMonitor.shared.removeObserver(memoryPressureToken)
        }
        NotificationCenter.default.removeObserver(self)
    }

    @objc func openFolder(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = L10n.t("打开", "Open")
        panel.message = L10n.t("选择一个包含图像的文件夹", "Choose a folder containing images")

        guard panel.runModal() == .OK, let url = panel.url else { return }
        openFolder(at: url)
    }

    /// Finder「打开方式」、拖到 Dock 或命令行传入目录/图片文件。
    func openURL(at url: URL) {
        loadViewIfNeeded()

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            NSLog("[HDRViewer] path does not exist: \(url.path)")
            showTransientStatus(L10n.t("找不到文件：\(url.lastPathComponent)", "File not found: \(url.lastPathComponent)"))
            return
        }

        if isDirectory.boolValue {
            openFolder(at: url)
        } else {
            openImageFile(at: url)
        }
    }

    private func handleDroppedURLs(_ urls: [URL]) {
        guard let first = urls.first else { return }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: first.path, isDirectory: &isDirectory) else {
            showTransientStatus(L10n.t("找不到文件：\(first.lastPathComponent)", "File not found: \(first.lastPathComponent)"))
            return
        }
        if isDirectory.boolValue {
            openFolder(at: first)
        } else {
            openURL(at: first)
        }
    }

    private func openImageFile(at url: URL) {
        guard FormatRegistry.isSupported(url: url) else {
            NSLog("[HDRViewer] unsupported image: \(url.path)")
            showTransientStatus(L10n.t(
                "不支持的文件类型：\(url.lastPathComponent)",
                "Unsupported file type: \(url.lastPathComponent)"
            ))
            return
        }

        let imageURL = url.resolvingSymlinksInPath().standardizedFileURL
        let folderURL = imageURL.deletingLastPathComponent()
        // 从 Finder 打开单张图时，用户期望看到图片本身，而不是上次留下的网格。
        setViewMode(.loupe, persist: false)
        openFolder(at: folderURL, pendingImage: imageURL)
    }

    func openFolder(at url: URL) {
        openFolder(at: url, pendingImage: nil)
    }

    private func openFolder(at url: URL, pendingImage: URL?) {
        loadViewIfNeeded()

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            NSLog("[HDRViewer] not a directory: \(url.path)")
            recentFolders.remove(url)
            scanIndexStore.remove(for: url)
            return
        }

        // 统一用真实路径作为根：扫描结果、FSEvents 事件和持久化索引都以
        // canonical 路径为准，避免 /tmp 这类系统链接导致两套 URL 混在一起。
        rootURL = FolderScanner.canonicalRoot(url)
        pendingOpenImageURL = pendingImage
        recentFolders.add(url)
        // 缩略图 key 是内容寻址的，换目录后旧条目依然有效；这里只清掉
        // 上一个目录的在途请求，内存缓存留给回访同目录时直接命中。
        thumbnailProvider.cancelPendingRequests()
        folderWatcher.start(url: url)
        startScan(preserveSelection: false)
    }

    @objc private func openRecent(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        openFolder(at: url)
    }

    /// 工具栏「最近」菜单每次弹出前重建，保证列表是最新的。
    func rebuildRecentMenu(into menu: NSMenu) {
        menu.removeAllItems()

        let urls = recentFolders.urls
        guard !urls.isEmpty else {
            let empty = NSMenuItem(title: L10n.t("暂无最近文件夹", "No Recent Folders"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
            return
        }

        for url in urls {
            let item = NSMenuItem(
                title: url.lastPathComponent,
                action: #selector(openRecent(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = url
            item.toolTip = url.path
            menu.addItem(item)
        }
    }

    func refresh() {
        guard rootURL != nil else { return }
        startScan()
    }

    // MARK: - 查看菜单

    /// 外层侧栏（目录树 + 信息面板）的显示/隐藏。
    func toggleSidebar() {
        guard let item = sidebarSplitItem else { return }
        let collapsing = !item.isCollapsed
        // 折叠时宽度归零，显式宽度约束会和折叠布局冲突，必须先拆掉；
        // 展开后按记住的宽度重新钉住。
        if collapsing {
            unpinSidebarWidth()
            item.animator().isCollapsed = true
        } else {
            item.animator().isCollapsed = false
            let width = min(
                max(lastExpandedSidebarWidth, item.minimumThickness),
                item.maximumThickness
            )
            DispatchQueue.main.async { [weak self] in
                self?.pinSidebarWidth(width)
            }
        }
        updateSidebarEdgeHandle()
    }

    var isSidebarCollapsed: Bool { sidebarSplitItem?.isCollapsed ?? false }

    /// 左缘命中带按下：先展开目录栏，再记录拖动起点。
    private func beginSidebarEdgeDrag() {
        guard let item = sidebarSplitItem, let splitView = splitViewController?.splitView else { return }
        isSidebarEdgeDragging = true
        // 只在真正折叠时才展开；对已展开的项重复赋 false 会让 AppKit
        // 排一次「恢复原宽度」的布局，把拖动结果覆盖掉。
        if item.isCollapsed {
            item.isCollapsed = false
            splitView.layoutSubtreeIfNeeded()
        }
        // 折叠时侧栏视图留在 split view 里但宽度为 0。
        var start = browserViewController.view.frame.width
        if start < item.minimumThickness {
            // 展开尚未布局完成（或尚未恢复宽度），退回折叠前记录的宽度。
            start = min(max(lastExpandedSidebarWidth, item.minimumThickness), item.maximumThickness)
            splitView.setPosition(start, ofDividerAt: 0)
        }
        sidebarDragStartPosition = start
    }

    /// 左缘命中带拖动：按相对按下位置的累计位移调整目录栏宽度。
    private func dragSidebar(by delta: CGFloat) {
        guard let splitView = splitViewController?.splitView,
              let item = sidebarSplitItem
        else { return }
        let target = min(
            max(sidebarDragStartPosition + delta, item.minimumThickness),
            item.maximumThickness
        )
        splitView.setPosition(target, ofDividerAt: 0)
    }

    /// 用户拖动分隔线：`NSSplitViewItem` 的内部约束会在下一帧把宽度算回旧值，
    /// 所以必须把落点写进显式宽度约束，让布局按新宽度解算。
    private func sidebarDidResize(to width: CGFloat) {
        guard !isUpdatingSidebarWidthConstraint else { return }
        isUpdatingSidebarWidthConstraint = true
        pinSidebarWidth(width)
        isUpdatingSidebarWidthConstraint = false
    }

    /// 给侧栏 wrapper 安装宽度约束；首次调用时创建，之后只更新常量。
    private func pinSidebarWidth(_ width: CGFloat) {
        guard let wrapper = browserViewController.view.superview else { return }
        if let sidebarWidthConstraint {
            sidebarWidthConstraint.constant = width
            return
        }
        let constraint = wrapper.widthAnchor.constraint(equalToConstant: width)
        // 999 略低于 required：窗口窄到放不下时允许被打破，不会触发约束冲突。
        constraint.priority = NSLayoutConstraint.Priority(999)
        constraint.isActive = true
        sidebarWidthConstraint = constraint
    }

    /// 折叠时解除宽度约束，否则它会和「宽度归零」的折叠布局打架。
    private func unpinSidebarWidth() {
        sidebarWidthConstraint?.isActive = false
        sidebarWidthConstraint = nil
    }

    private func endSidebarEdgeDrag() {
        isSidebarEdgeDragging = false
        updateSidebarEdgeHandle()
    }

    /// 折叠时露出左缘命中带。拖动期间必须保持可见，
    /// 否则手柄一隐藏，后续 mouseDragged 就送不到它。
    private func updateSidebarEdgeHandle() {
        let shouldHide = !(isSidebarCollapsed || isSidebarEdgeDragging)
        guard sidebarEdgeHandle.isHidden != shouldHide else { return }
        sidebarEdgeHandle.isHidden = shouldHide
        // 显隐后刷新光标矩形，否则折叠前后光标不会切换。
        view.window?.invalidateCursorRects(for: sidebarEdgeHandle)
    }

    /// 右缘命中带按下：先展开信息面板，再记录拖动起点。
    private func beginInspectorEdgeDrag() {
        guard let item = inspectorSplitItem, let splitView = splitViewController?.splitView else { return }
        isInspectorEdgeDragging = true
        item.isCollapsed = false
        splitView.layoutSubtreeIfNeeded()
        var width = metadataPanel.view.frame.width
        if width < item.minimumThickness {
            width = min(max(lastExpandedInspectorWidth, item.minimumThickness), item.maximumThickness)
            splitView.setPosition(splitView.bounds.width - width, ofDividerAt: 1)
        }
        inspectorDragStartWidth = width
    }

    /// 右缘命中带拖动：向左拖加宽，向右拖收窄。
    private func dragInspector(by delta: CGFloat) {
        guard let item = inspectorSplitItem, let splitView = splitViewController?.splitView else { return }
        let width = min(max(inspectorDragStartWidth - delta, item.minimumThickness), item.maximumThickness)
        splitView.setPosition(splitView.bounds.width - width, ofDividerAt: 1)
    }

    private func endInspectorEdgeDrag() {
        isInspectorEdgeDragging = false
        updateInspectorEdgeHandle()
    }

    /// 折叠时露出右缘命中带；拖动期间保持可见，理由同左缘。
    private func updateInspectorEdgeHandle() {
        let shouldHide = !(isMetadataHidden || isInspectorEdgeDragging)
        guard inspectorEdgeHandle.isHidden != shouldHide else { return }
        inspectorEdgeHandle.isHidden = shouldHide
        view.window?.invalidateCursorRects(for: inspectorEdgeHandle)
    }

    @objc private func splitViewDidResizeSubviews(_ notification: Notification) {
        if !isSidebarCollapsed {
            let width = browserViewController.view.frame.width
            if width >= (sidebarSplitItem?.minimumThickness ?? 0) {
                lastExpandedSidebarWidth = width
            }
        }
        if !isMetadataHidden {
            let width = metadataPanel.view.frame.width
            if width >= (inspectorSplitItem?.minimumThickness ?? 0) {
                lastExpandedInspectorWidth = width
            }
        }
        updateSidebarEdgeHandle()
        updateInspectorEdgeHandle()
    }

    #if DEBUG
    /// 调试用：走一遍左缘命中带的展开 / 拖动逻辑。
    func debugDragSidebarEdge(by delta: CGFloat) {
        NSLog(
            "[HDRViewer] sidebar edge begin hidden=\(sidebarEdgeHandle.isHidden) collapsed=\(isSidebarCollapsed)"
        )
        beginSidebarEdgeDrag()
        dragSidebar(by: delta)
        endSidebarEdgeDrag()
        NSLog(
            "[HDRViewer] sidebar edge delta=\(delta) collapsed=\(isSidebarCollapsed) width=\(browserViewController.view.frame.width)"
        )
    }

    /// 调试用：在窗口左缘注入真实鼠标拖动，覆盖命中测试与事件路由。
    func debugRealDragSidebarEdge(by delta: CGFloat) {
        guard let window = view.window else { return }
        let start = view.convert(NSPoint(x: 3, y: view.bounds.midY), to: nil)
        let end = NSPoint(x: start.x + delta, y: start.y)
        guard let down = NSEvent.mouseEvent(
                with: .leftMouseDown, location: start, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1),
              let drag = NSEvent.mouseEvent(
                with: .leftMouseDragged, location: end, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime + 0.05,
                windowNumber: window.windowNumber, context: nil,
                eventNumber: 2, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(
                with: .leftMouseUp, location: end, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime + 0.1,
                windowNumber: window.windowNumber, context: nil,
                eventNumber: 3, clickCount: 1, pressure: 0)
        else { return }
        NSApp.postEvent(up, atStart: true)
        NSApp.postEvent(drag, atStart: true)
        window.sendEvent(down)
    }
    #endif

    /// `persist` 为 false 时不写 UserDefaults——仅供 `--ui-script` 等调试
    /// 步骤使用：调试二进制与正式版同 bundle ID，持久化会污染真实偏好
    ///（曾把用户默认缩放模式改成填充）。
    func setZoomMode(
        _ mode: ViewPreferences.ZoomMode,
        persist: Bool = true,
        anchor: CGPoint? = nil
    ) {
        if persist { ViewPreferences.zoomMode = mode }
        imageViewController.setZoomMode(mode, anchor: anchor)
        onZoomModeChange?(mode)
        if mode == .actual {
            decode.requestFullResolution()
        }
    }

    /// Return 的循环切换；菜单、工具栏、G/E 统一走 `setViewMode`。
    func toggleViewMode() {
        setViewMode(viewMode == .grid ? .loupe : .grid)
    }

    /// 单张模式下 Return 的第一优先级：从 1:1、填充或自由缩放回到适应。
    /// 只有已经是适应状态时，Return 才继续承担切网格/单张的旧语义。
    @discardableResult
    func returnToFitIfNeeded() -> Bool {
        guard currentImage != nil,
              viewMode == .loupe,
              imageViewController.currentZoomMode != .fit || imageViewController.isImageZoomed
        else { return false }
        setZoomMode(.fit)
        return true
    }

    /// 网格模式的方向键由路由先确保焦点在网格上，再由网格的 keyDown 处理。
    func focusGridForNavigation() {
        gridViewController.focus()
    }

    /// Finder 式 Cmd+F：网格筛选文件名，单张模式搜索目录。
    func focusSearch() {
        if viewMode == .grid {
            gridViewController.focusFilter()
        } else {
            browserViewController.focusSearch()
        }
    }

    /// 切换网格 / 单张。菜单、工具栏按钮和 G/E 快捷键都汇聚到这里；
    /// 进入网格时把键盘焦点交给网格，返回单张时交回目录树（沿用既有焦点模型）。
    func setViewMode(_ mode: ViewPreferences.ViewMode, persist: Bool = true) {
        if mode == .grid {
            stopSlideshow()
        }
        if persist { ViewPreferences.viewMode = mode }
        let changed = viewMode != mode
        viewMode = mode
        contentContainer.setViewMode(mode)
        filmstripViewController.setSort(
            key: gridViewController.currentSortKey,
            ascending: gridViewController.currentSortAscending
        )
        filmstripViewController.setSortControlsVisible(mode == .loupe)
        onViewModeChange?(mode)
        updateInspectorZoom()
        updateStatus()

        if mode == .grid {
            // 从单张进入网格时，胶片条可能没有滚到当前图片。
            filmstripViewController.revealCurrentSelection()
            focusNavigationView()
        } else if changed {
            browserViewController.focus()
        }
    }

    /// 键盘/菜单「放大」：以视图中心为锚点，步进 ×1.25。
    func zoomIn() {
        imageViewController.applyZoom(1.25)
    }

    /// 键盘/菜单「缩小」。
    func zoomOut() {
        imageViewController.applyZoom(1 / 1.25)
    }

    /// 图像区双击：已放大（zoom ≠ 1）时总是回到适应并复位平移；
    /// 未放大时在适应 ↔ 1:1 间切换。
    /// 双击是用户手势，持久化；调试脚本走 persist: false。
    func toggleFitActual(persist: Bool, anchor: CGPoint? = nil) {
        let current = imageViewController.currentZoomMode
        let target: ViewPreferences.ZoomMode
        if imageViewController.isImageZoomed {
            target = .fit
        } else {
            target = current == .actual ? .fit : .actual
        }
        // 回到适应时同时复位平移；双击放大到 1:1 仍围绕指针位置。
        setZoomMode(target, persist: persist, anchor: target == .fit ? nil : anchor)
    }

    func setBackground(_ style: ViewPreferences.Background, persist: Bool = true) {
        if persist { ViewPreferences.background = style }
        imageViewController.applyBackground(style)
    }

    func setThumbnailSize(_ size: ViewPreferences.ThumbnailSize, persist: Bool = true) {
        if persist { ViewPreferences.thumbnailSize = size }
        filmstripViewController.applyThumbnailSizePreference()
    }

    func toggleDebugInfo() {
        setHUDVisible(!showsDebugInfo, persist: true)
    }

    private func setHUDVisible(_ visible: Bool, persist: Bool) {
        showsDebugInfo = visible
        imageViewController.setDebugInfoVisible(visible)
        if persist {
            UserDefaults.standard.set(visible, forKey: "HDRViewer.showHUD")
        }
    }

    /// 切换增益图融合实现并重新解码当前图像。
    func toggleSelfFusion() {
        let enabled = !DecodePreferences.useSelfFusion
        UserDefaults.standard.set(enabled, forKey: DecodePreferences.selfFusionKey)
        NSLog("[HDRViewer] self fusion \(enabled ? "on" : "off")")

        // 缓存 key 不含融合开关；先清空内存/大图缓存，否则会命中旧解码结果。
        decode.applyMemoryBudget()
        decode.reloadCurrent()
    }

    /// RAW 高光余量：写偏好并去抖重解码当前图。
    ///
    /// `extendedDynamicRangeAmount` 只在解码时生效，缓存 key 也不含它，
    /// 所以必须先清空缓存再重解；连续拖动时只保留最后一次。
    private func setRawExtendedDynamicRangeAmount(_ amount: Float) {
        let clamped = ViewPreferences.clampedRawExtendedDynamicRange(amount)
        ViewPreferences.rawExtendedDynamicRangeAmount = clamped
        NSLog("[HDRViewer] raw EDR \(String(format: "%.1f", clamped))")

        rawEDRReloadWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let item = self.currentImage else { return }
            guard RawImageDecoder.supportedExtensions.contains(item.url.pathExtension.lowercased())
            else { return }
            self.decode.applyMemoryBudget()
            self.decode.reloadCurrent()
        }
        rawEDRReloadWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    /// 同步 RAW 滑杆的显隐、当前值和实测峰值。
    private func updateRawEDRControl(loaded: LoadedImage, item: ImageItem) {
        let isRaw = RawImageDecoder.supportedExtensions.contains(item.url.pathExtension.lowercased())
        metadataPanel.updateRawEDR(
            isRaw: isRaw,
            amount: ViewPreferences.rawExtendedDynamicRangeAmount,
            measuredHeadroom: loaded.metadata.contentHeadroom
        )
    }

    /// 菜单入口：调整所有内存缓存的上限（查看器解码、缩略图、预览、gain map、动画帧）。
    func setMemoryCacheLimit(bytes: Int, announce: Bool = true) {
        MemoryCachePreferences.set(bytes)
        applyMemoryCacheBudget()
        guard announce else { return }

        let effective = MemoryCachePreferences.configuredBytes
        let text = bytes == 0
            ? L10n.t("自动（\(MemoryCachePreferences.formatted(effective))）", "Auto (\(MemoryCachePreferences.formatted(effective)))")
            : MemoryCachePreferences.formatted(effective)
        showTransientStatus(L10n.t("内存缓存上限 \(text)", "Memory cache limit \(text)"))
    }

    /// 按当前偏好重新应用所有内存缓存上限（多窗口共享同一设置）。
    func applyMemoryCacheBudget() {
        decode.applyMemoryBudget()
        thumbnailProvider.applyMemoryBudget()
        sdrToHDR.applyMemoryBudget()
        imageViewController.applyMemoryBudget()
    }

    /// 菜单入口：大图解码尺寸（0 表示全尺寸）。
    func setDecodeDimension(_ value: Int) {
        DecodePreferences.setMaxDecodeDimension(value)
        // 尺寸变了，旧缓存里的图不能再用；清掉后按新设置重新解码当前图。
        decode.applyMemoryBudget()

        let text = value > 0
            ? L10n.t("长边 ≤ \(value)", "Long edge ≤ \(value)")
            : L10n.t("全尺寸", "Full size")
        showTransientStatus(L10n.t("大图解码 \(text)", "Large image decoding \(text)"))

        decode.reloadCurrent()
    }

    /// 菜单入口：清理缩略图磁盘缓存。
    func clearThumbnailCache() {
        guard let window = view.window else { return }

        thumbnailProvider.diskCacheSize { [weak self] bytes in
            guard let self else { return }
            let sizeText = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)

            let alert = NSAlert()
            alert.messageText = L10n.t("清理缩略图缓存？", "Clear thumbnail cache?")
            alert.informativeText = L10n.t(
                "当前占用 \(sizeText)。清理后胶片条缩略图会重新生成，原图不受影响。",
                "Currently using \(sizeText). Thumbnails will be regenerated; originals are not affected."
            )
            alert.addButton(withTitle: L10n.t("清理", "Clear"))
            alert.addButton(withTitle: L10n.t("取消", "Cancel"))

            alert.beginSheetModal(for: window) { [weak self] response in
                guard response == .alertFirstButtonReturn, let self else { return }

                self.thumbnailProvider.clearDiskCache { released in
                    self.filmstripViewController.reloadThumbnails()
                    self.gridViewController.reloadThumbnails()
                    let freedText = ByteCountFormatter.string(fromByteCount: released, countStyle: .file)
                    self.showTransientStatus(L10n.t("已清理缩略图缓存 \(freedText)", "Thumbnail cache cleared, freed \(freedText)"))
                    NSLog("[HDRViewer] thumbnail cache cleared by user: \(released) bytes")
                }
            }
        }
    }

    /// 菜单入口：清空跨会话扫描索引。
    func clearScanIndex() {
        guard let window = view.window else { return }

        scanIndexStore.size { [weak self] bytes in
            guard let self else { return }
            let sizeText = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)

            let alert = NSAlert()
            alert.messageText = L10n.t("清理扫描索引？", "Clear scan index?")
            alert.informativeText = L10n.t(
                "当前占用 \(sizeText)。清理后下次打开文件夹会重新扫描，原图与缩略图不受影响。",
                "Currently using \(sizeText). Folders will be rescanned next time; originals and thumbnails are not affected."
            )
            alert.addButton(withTitle: L10n.t("清理", "Clear"))
            alert.addButton(withTitle: L10n.t("取消", "Cancel"))

            alert.beginSheetModal(for: window) { [weak self] response in
                guard response == .alertFirstButtonReturn, let self else { return }
                self.scanIndexStore.removeAll { released in
                    let freedText = ByteCountFormatter.string(fromByteCount: released, countStyle: .file)
                    self.showTransientStatus(L10n.t("已清理扫描索引 \(freedText)", "Scan index cleared, freed \(freedText)"))
                    NSLog("[HDRViewer] scan index cleared by user: \(released) bytes")
                }
            }
        }
    }

    @objc func togglePlayback(_ sender: Any?) {
        if isSlideshowActive {
            toggleSlideshowPause()
            return
        }
        imageViewController.togglePlayback()
    }

    /// 只控制当前图的动画帧播放，不受幻灯片状态影响；菜单「动画」子菜单使用。
    func toggleAnimationPlayback() {
        imageViewController.togglePlayback()
    }

    @objc func rotateImageLeft(_ sender: Any?) {
        rotateCurrentImage(by: -1)
    }

    @objc func rotateImageRight(_ sender: Any?) {
        rotateCurrentImage(by: 1)
    }

    private func rotateCurrentImage(by delta: Int) {
        guard let item = currentImage else { return }
        rotate(item, by: delta)
    }

    private func rotate(_ item: ImageItem, by delta: Int) {
        let current = adjustmentStore.rotation(for: item)
        let next = (current + delta).normalizedQuarterTurns
        guard next != current else { return }
        adjustmentStore.setRotation(next, for: item)
        if currentImage?.isSameFile(as: item) == true {
            imageViewController.setRotationQuarterTurns(next, resetView: true)
            updateBackdrop(for: item, animated: false)
        }
        filmstripViewController.reloadThumbnail(for: item)
        gridViewController.reloadThumbnail(for: item)
    }

    @objc func previousFrame(_ sender: Any?) {
        imageViewController.stepFrame(by: -1)
    }

    @objc func nextFrame(_ sender: Any?) {
        imageViewController.stepFrame(by: 1)
    }

    // MARK: - 幻灯片

    func toggleSlideshow() {
        guard isSlideshowActive else {
            startSlideshow()
            return
        }
        if slideshowPaused {
            toggleSlideshowPause()
        } else {
            stopSlideshow()
        }
    }

    /// 工具栏 / 菜单入口：未播放时先弹出播放设置；播放中则按图标语义继续或停止。
    func toggleSlideshowWithSetup() {
        guard isSlideshowActive else {
            presentSlideshowSetup()
            return
        }
        if slideshowPaused {
            toggleSlideshowPause()
        } else {
            stopSlideshow()
        }
    }

    private func presentSlideshowSetup() {
        let setup = SlideshowSetupView(frame: NSRect(x: 0, y: 0, width: 400, height: 190))
        let alert = NSAlert()
        alert.messageText = L10n.t("幻灯片播放", "Slideshow")
        alert.informativeText = L10n.t(
            "设置本次播放参数；这些设置会保存，下次沿用。",
            "Configure this slideshow. These settings are saved for next time."
        )
        alert.accessoryView = setup
        alert.addButton(withTitle: L10n.t("开始播放", "Start"))
        alert.addButton(withTitle: L10n.t("取消", "Cancel"))

        if let window = view.window {
            alert.beginSheetModal(for: window) { [weak self] response in
                guard response == .alertFirstButtonReturn, let self else { return }
                setup.applyToPreferences()
                self.startSlideshow()
            }
        } else {
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            setup.applyToPreferences()
            startSlideshow()
        }
    }

    func startSlideshow() {
        guard !isSlideshowActive else { return }
        if viewMode == .grid {
            setViewMode(.loupe)
        }
        let items = slideshowItems()
        guard !items.isEmpty else {
            showTransientStatus(L10n.t(
                "当前文件夹没有可播放的图片",
                "No playable images in the current folder"
            ))
            return
        }
        let playlist = SlideshowPlaylist(
            items: items,
            startingAt: currentImage,
            shuffle: SlideshowPreferences.shuffle
        )
        slideshowPlaylist = playlist
        slideshowPaused = false
        onSlideshowStarted?()
        if SlideshowPreferences.immersive {
            onRequestImmersiveMode?()
        }
        imageViewController.setSlideshowActive(true)
        updateSlideshowStatus()
        onSlideshowStateChange?()

        guard let first = playlist.current else { return }
        if currentImage?.isSameFile(as: first) == true,
           lastDisplayedItem?.isSameFile(as: first) == true {
            scheduleSlideshowTimer()
            prewarmSlideshow()
        } else {
            showSlideshowItem(first)
        }
    }

    func stopSlideshow() {
        guard isSlideshowActive else { return }
        cancelSlideshowReadinessWait()
        slideshowTimer?.invalidate()
        slideshowTimer = nil
        slideshowPlaylist = nil
        slideshowPaused = false
        imageViewController.setSlideshowActive(false)
        updateStatus()
        onSlideshowStateChange?()
        decode.prefetchNeighbors()
        onSlideshowStopped?()
    }

    func toggleSlideshowPause() {
        guard isSlideshowActive else { return }
        slideshowPaused.toggle()
        cancelSlideshowReadinessWait()
        if slideshowPaused {
            slideshowTimer?.invalidate()
            slideshowTimer = nil
        } else {
            scheduleSlideshowTimer()
        }
        updateSlideshowStatus()
        onSlideshowStateChange?()
    }

    func slideshowStep(_ offset: Int) {
        guard var playlist = slideshowPlaylist else { return }
        cancelSlideshowReadinessWait()
        if offset >= 0 {
            playlist.advance()
        } else {
            playlist.rewind()
        }
        slideshowPlaylist = playlist
        showSlideshowItem()
        updateSlideshowStatus()
        onSlideshowStateChange?()
    }

    func toggleSlideshowShuffle() {
        SlideshowPreferences.shuffle.toggle()
        restartSlideshowIfNeeded()
        onSlideshowStateChange?()
    }

    func toggleSlideshowSubfolders() {
        SlideshowPreferences.includeSubfolders.toggle()
        restartSlideshowIfNeeded()
        onSlideshowStateChange?()
    }

    func setSlideshowInterval(_ interval: TimeInterval) {
        SlideshowPreferences.interval = interval
        if isSlideshowActive, !slideshowPaused {
            scheduleSlideshowTimer()
            updateSlideshowStatus()
        }
    }

    func setSlideshowTransition(_ transition: SlideshowTransition) {
        SlideshowPreferences.transition = transition
    }

    func toggleSlideshowImmersive() {
        SlideshowPreferences.immersive.toggle()
        if isSlideshowActive, SlideshowPreferences.immersive {
            onRequestImmersiveMode?()
        }
        onSlideshowStateChange?()
    }

    private func slideshowItems() -> [ImageItem] {
        guard SlideshowPreferences.includeSubfolders, let folder = currentFolderURL else {
            return currentFolderItems
        }
        let subtree = browserViewController.imagesInSubtree(of: folder)
        guard !subtree.isEmpty else { return currentFolderItems }
        let directPaths = Set(currentFolderItems.map(\.url.path))
        return currentFolderItems + subtree.filter { !directPaths.contains($0.url.path) }
    }

    private func restartSlideshowIfNeeded() {
        guard isSlideshowActive else { return }
        let wasPaused = slideshowPaused
        let current = slideshowPlaylist?.current ?? currentImage
        let items = slideshowItems()
        guard !items.isEmpty else {
            stopSlideshow()
            return
        }
        let playlist = SlideshowPlaylist(
            items: items,
            startingAt: current,
            shuffle: SlideshowPreferences.shuffle
        )
        slideshowPlaylist = playlist
        slideshowPaused = wasPaused
        cancelSlideshowReadinessWait()
        updateSlideshowStatus()
        slideshowTimer?.invalidate()
        slideshowTimer = nil
        guard let first = playlist.current else { return }
        if wasPaused {
            showSlideshowItem(first)
        } else if currentImage?.isSameFile(as: first) == true,
                  lastDisplayedItem?.isSameFile(as: first) == true {
            scheduleSlideshowTimer()
            prewarmSlideshow()
        } else {
            showSlideshowItem(first)
        }
    }

    private func showSlideshowItem(_ item: ImageItem? = nil) {
        guard let playlist = slideshowPlaylist,
              let target = item ?? playlist.current
        else {
            stopSlideshow()
            return
        }
        let alreadyShowing = currentImage?.isSameFile(as: target) == true
            && lastDisplayedItem?.isSameFile(as: target) == true

        isAdvancingSlideshow = true
        showImage(target, playlist: playlist.items)
        isAdvancingSlideshow = false

        if alreadyShowing {
            slideshowDidDisplay(target)
        } else {
            prewarmSlideshow()
        }
    }

    private func slideshowDidDisplay(_ item: ImageItem) {
        guard let playlist = slideshowPlaylist,
              !slideshowPaused,
              let current = playlist.current,
              current.isSameFile(as: item)
        else { return }
        scheduleSlideshowTimer()
        prewarmSlideshow()
        updateSlideshowStatus()
        onSlideshowStateChange?()
    }

    private func slideshowDidFail(_ item: ImageItem) {
        guard let playlist = slideshowPlaylist,
              let current = playlist.current,
              current.isSameFile(as: item),
              !slideshowPaused
        else { return }
        showTransientStatus(L10n.t(
            "幻灯片跳过无法解码的图片",
            "Slideshow skipped an image that could not be decoded"
        ))
        scheduleSlideshowTimer(after: 1)
    }

    private func advanceSlideshow() {
        guard var playlist = slideshowPlaylist, !slideshowPaused else { return }
        cancelSlideshowReadinessWait()
        playlist.advance()
        slideshowPlaylist = playlist
        showSlideshowItem()
        updateSlideshowStatus()
        onSlideshowStateChange?()
    }

    /// 自动切图前先确认下一张已经解码，且（开启 AI HDR 时）gain map 已生成。
    /// 未就绪就保持当前画面并短轮询，临时拉长有效间隔，避免切过去再闪。
    private func autoAdvanceSlideshowWhenReady() {
        guard let playlist = slideshowPlaylist, !slideshowPaused else { return }
        if let next = playlist.peekNext(),
           !MemoryPressureMonitor.shared.shouldPausePrefetch,
           !isSlideshowItemReady(next) {
            let now = ProcessInfo.processInfo.systemUptime
            if slideshowReadinessDeadline == nil {
                slideshowReadinessDeadline = now + 6
                isWaitingForSlideshowCache = true
                updateSlideshowStatus()
                NSLog("[HDRViewer] slideshow waiting for cache \(next.displayPath)")
            }
            if let deadline = slideshowReadinessDeadline, now < deadline {
                scheduleSlideshowReadinessRetry()
                return
            }
        }
        cancelSlideshowReadinessWait()
        advanceSlideshow()
    }

    private func isSlideshowItemReady(_ item: ImageItem) -> Bool {
        guard let loaded = decode.cachedImage(for: item) else { return false }
        guard sdrToHDR.isEnabled,
              sdrToHDR.isAvailable,
              SDRToHDRController.supports(loaded)
        else { return true }
        return sdrToHDR.hasCachedGainMap(for: item, loaded: loaded)
    }

    private func scheduleSlideshowReadinessRetry() {
        slideshowReadinessTimer?.invalidate()
        let timer = Timer(timeInterval: 0.25, repeats: false) { [weak self] _ in
            self?.autoAdvanceSlideshowWhenReady()
        }
        RunLoop.main.add(timer, forMode: .common)
        slideshowReadinessTimer = timer
    }

    private func cancelSlideshowReadinessWait() {
        slideshowReadinessTimer?.invalidate()
        slideshowReadinessTimer = nil
        slideshowReadinessDeadline = nil
        isWaitingForSlideshowCache = false
    }

    private func updateSlideshowStatus() {
        guard let playlist = slideshowPlaylist else { return }
        if isWaitingForSlideshowCache {
            statusLabel.stringValue = L10n.t(
                "幻灯片 \(playlist.positionNumber) / \(playlist.count) · 准备缓存…",
                "Slideshow \(playlist.positionNumber) / \(playlist.count) · preparing cache…"
            )
        } else {
            statusLabel.stringValue = L10n.t(
                "幻灯片 \(playlist.positionNumber) / \(playlist.count)",
                "Slideshow \(playlist.positionNumber) / \(playlist.count)"
            )
        }
        imageViewController.updateSlideshowBar(
            index: playlist.positionNumber,
            count: playlist.count,
            isPaused: slideshowPaused
        )
    }

    private func scheduleSlideshowTimer(after interval: TimeInterval? = nil) {
        slideshowTimer?.invalidate()
        slideshowTimer = nil
        cancelSlideshowReadinessWait()
        guard isSlideshowActive, !slideshowPaused else { return }
        let timer = Timer(timeInterval: interval ?? SlideshowPreferences.interval, repeats: false) {
            [weak self] _ in
            self?.autoAdvanceSlideshowWhenReady()
        }
        RunLoop.main.add(timer, forMode: .common)
        slideshowTimer = timer
    }

    private func prewarmSlideshow() {
        guard let playlist = slideshowPlaylist else { return }
        decode.prewarm(items: playlist.upcoming(limit: 3))
    }

    #if DEBUG
    func debugToggleMetadataCollapse() {
        toggleMetadata()
    }
    func debugSetFilmstripHidden(_ hidden: Bool) {
        contentContainer.setFilmstripHidden(hidden, persist: false)
    }
    func debugCaptureBackdrop(to path: String) {
        guard let rep = backdropView.bitmapImageRepForCachingDisplay(in: backdropView.bounds) else { return }
        backdropView.cacheDisplay(in: backdropView.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: path))
        NSLog("[HDRViewer] backdrop snapshot \(path)")
    }

    #if DEBUG
    func debugCaptureGrid(to path: String) {
        gridViewController.debugCapture(to: path)
    }

    func debugGridMove(_ direction: String) {
        gridViewController.debugMove(direction)
    }
    // 调试路径一律 persist: false：`--ui-script` 是验收工具，不允许改写
    // 用户的真实偏好（同 bundle ID 共享 defaults）。
    func debugSetZoom(_ raw: Int) { if let m = ViewPreferences.ZoomMode(rawValue: raw) { setZoomMode(m, persist: false) } }
    /// 调试用：模拟图像区双击（不持久化）。
    func debugToggleFitActual() { toggleFitActual(persist: false) }
    func debugSetBackground(_ raw: Int) { if let b = ViewPreferences.Background(rawValue: raw) { setBackground(b, persist: false) } }
    func debugSetThumb(_ raw: Int) { if let t = ViewPreferences.ThumbnailSize(rawValue: raw) { setThumbnailSize(t, persist: false) } }
    /// 调试用：切换网格 / 单张（不持久化）。
    func debugSetViewMode(_ raw: Int) {
        if let m = ViewPreferences.ViewMode(rawValue: raw) { setViewMode(m, persist: false) }
    }
    func debugSearch(_ query: String) { browserViewController.debugSearch(query) }
    func debugToggleSection(_ title: String) { metadataPanel.debugToggleSection(title) }
    func debugHistogramMode(_ rgb: Bool) { metadataPanel.debugSetHistogramMode(rgb) }
    #endif

    /// 调试用：信息面板滚到底部。
    func debugCopyMetadata() {
        metadataPanel.debugCopyAll()
    }

    func debugScrollMetadataToBottom() {
        metadataPanel.debugScrollToBottom()
    }

    /// 调试用：按标题选中目录。
    func debugSelectFolder(titled title: String) {
        NSLog("[HDRViewer] uiScript folder \(title)")
        browserViewController.debugSelectFolder(titled: title)
    }

    /// 调试用：模拟一次目录行点击。
    func debugClickFolder(titled title: String) {
        NSLog("[HDRViewer] uiScript click \(title)")
        browserViewController.debugClickFolder(titled: title)
    }

    /// 调试用：按文件名选中当前目录里的一张图。
    func debugSelectImage(named name: String) {
        NSLog("[HDRViewer] uiScript image \(name) candidates=\(currentFolderItems.map { $0.url.lastPathComponent })")
        guard let item = currentFolderItems.first(where: { $0.url.lastPathComponent == name }) else { return }
        filmstripViewController.select(item: item)
    }
    #endif

    /// 折叠/展开胶片条（供菜单与调试使用）。
    func toggleFilmstrip() {
        contentContainer.toggleFilmstrip()
    }

    var isMetadataHidden: Bool { inspectorSplitItem?.isCollapsed ?? false }
    var isFilmstripHidden: Bool { contentContainer.isFilmstripHidden }
    /// 当前目录有没有直接图片；没有时胶片条整条隐藏，工具栏开关也应禁用。
    var isFilmstripAvailable: Bool { contentContainer.isFilmstripAvailable }
    /// 禅模式收起目录栏后，本地按键监听用它决定左右键是否还能切图。
    var hasNavigableImages: Bool { browserViewController.selectedFolderHasImages }
    var hasOpenFolder: Bool { rootURL != nil }

    private var zenRestoreState: (sidebar: Bool, inspector: Bool, filmstrip: Bool, hud: Bool)?
    var isZenMode: Bool { zenRestoreState != nil }
    /// 原生全屏同样属于沉浸浏览：预览铺到窗口顶边，不留标题栏安全区。
    private var isWindowFullScreen = false

    func setWindowFullScreen(_ fullScreen: Bool) {
        guard isWindowFullScreen != fullScreen else { return }
        isWindowFullScreen = fullScreen
        updateImmersiveLayout()
    }

    private func updateImmersiveLayout() {
        contentContainer.setImageFullBleed(isZenMode || isWindowFullScreen)
    }

    /// F：一键收起左右侧栏、胶片条和 HUD；再按恢复进入前的状态。
    func toggleZenMode() {
        guard let sidebar = sidebarSplitItem, let inspector = inspectorSplitItem else { return }

        if let restore = zenRestoreState {
            // 先把胶片条 / 预览 inset 的动画排好，再启动侧栏宽度动画，
            // 三者使用同一时长，避免图像 fit 在不同阶段先后到位。
            contentContainer.setFilmstripHidden(restore.filmstrip, persist: false)
            setHUDVisible(restore.hud, persist: false)
            zenRestoreState = nil
            updateImmersiveLayout()
            updateSidebarEdgeHandle()
            updateInspectorEdgeHandle()
            animateZenLayout(
                sidebar: sidebar,
                inspector: inspector,
                sidebarCollapsed: restore.sidebar,
                inspectorCollapsed: restore.inspector,
                restoreFocus: true
            )
            return
        }

        // 两侧已经手工收起时，F 作为“全部展开”。
        if sidebar.isCollapsed, inspector.isCollapsed {
            animateZenLayout(
                sidebar: sidebar,
                inspector: inspector,
                sidebarCollapsed: false,
                inspectorCollapsed: false,
                restoreFocus: true
            )
            updateSidebarEdgeHandle()
            updateInspectorEdgeHandle()
            return
        }

        enterZenMode()
    }

    /// 只进入禅模式，不做“全部展开”的特殊处理；供幻灯片沉浸选项使用。
    func enterZenMode() {
        guard let sidebar = sidebarSplitItem, let inspector = inspectorSplitItem,
              zenRestoreState == nil
        else { return }

        zenRestoreState = (
            sidebar.isCollapsed,
            inspector.isCollapsed,
            contentContainer.isFilmstripHidden,
            showsDebugInfo
        )
        // 进入禅模式先把预览铺满；退出时先恢复安全区。
        // 约束和 inset 动画先排好，再启动侧栏宽度动画，三者同时过渡。
        updateImmersiveLayout()
        contentContainer.setFilmstripHidden(true, persist: false)
        setHUDVisible(false, persist: false)
        updateSidebarEdgeHandle()
        updateInspectorEdgeHandle()
        animateZenLayout(
            sidebar: sidebar,
            inspector: inspector,
            sidebarCollapsed: true,
            inspectorCollapsed: true,
            restoreFocus: false
        )
    }

    /// zen 切换会改变网格宽度和滚动范围；动画结束后把选中项滚回视野。
    private func animateZenLayout(
        sidebar: NSSplitViewItem,
        inspector: NSSplitViewItem,
        sidebarCollapsed: Bool,
        inspectorCollapsed: Bool,
        restoreFocus: Bool
    ) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.allowsImplicitAnimation = true
            sidebar.animator().isCollapsed = sidebarCollapsed
            inspector.animator().isCollapsed = inspectorCollapsed
        } completionHandler: { [weak self] in
            guard let self else { return }
            self.filmstripViewController.revealCurrentSelection()
            if self.viewMode == .grid {
                self.gridViewController.revealCurrentSelection()
            }
            if restoreFocus {
                self.focusNavigationView()
            }
        }
    }

    /// 工具栏右侧的状态文字由 MainWindowController 装进 custom toolbar item。
    var statusToolbarView: NSView { statusLabel }

    private func updateInspectorZoom() {
        metadataPanel.updateZoom(
            percent: zoomPercent,
            visible: currentImage != nil && viewMode == .loupe
        )
    }

    func toggleMetadata(persist: Bool = true) {
        guard let item = inspectorSplitItem else { return }
        let collapsed = !item.isCollapsed
        item.animator().isCollapsed = collapsed
        updateInspectorEdgeHandle()
        if persist { UserDefaults.standard.set(collapsed, forKey: "HDRViewer.MetadataHidden") }
    }

    /// 旧菜单/调试入口：现在信息面板是右侧 inspector，折叠即隐藏。
    /// 调试链路不持久化（见 setZoomMode 的注释）。
    func toggleMetadataCollapse() {
        toggleMetadata(persist: false)
    }

    func toggleFilmstripVisibility() {
        contentContainer.setFilmstripHidden(!contentContainer.isFilmstripHidden)
    }

    func selectPreviousImage() {
        filmstripViewController.selectRelative(offset: -1)
    }

    func selectNextImage() {
        filmstripViewController.selectRelative(offset: 1)
    }

    func selectBoundaryImage(last: Bool) {
        guard hasNavigableImages else { return }
        if viewMode == .grid {
            gridViewController.selectBoundary(last: last)
        } else {
            filmstripViewController.selectBoundary(last: last)
        }
    }

    private func startScan(preserveSelection: Bool = true) {
        guard let rootURL else { return }
        stopSlideshow()

        scanTask?.cancel()
        if preserveSelection {
            decode.cancelPrefetch()
        } else {
            clearCurrentImage()
        }
        scanGeneration &+= 1
        let generation = scanGeneration
        if !preserveSelection {
            browserViewController.clear()
            filmstripViewController.clear()
            gridViewController.showPlaceholder(L10n.t("正在扫描…", "Scanning…"))
            contentContainer.setFilmstripAvailable(false)
            currentFolderURL = nil
            currentFolderItems = []
            currentFolderDisplayName = nil
            currentFolderEmptyHint = ""
            appliedScanRoot = nil
            appliedScanFingerprint = nil
        }
        browserViewController.beginScanning()
        statusLabel.stringValue = L10n.t("扫描中…", "Scanning…")

        let cacheKey = rootURL.standardizedFileURL.path
        if !preserveSelection, let cached = cachedScan(for: cacheKey) {
            NSLog("[HDRViewer] scan cache hit \(rootURL.path)")
            finishScan(cached.result, root: rootURL, generation: generation)
            return
        }

        // 跨会话索引：后台读取，先到先显示；随后仍跑一次全量扫描校正。
        // 扫描若已完成则不再应用索引，避免用旧列表覆盖刚扫出的结果。
        if !preserveSelection {
            scanIndexStore.loadSnapshot(for: rootURL) { [weak self] snapshot in
                guard let self,
                      let snapshot,
                      self.isScanning,
                      self.scanGeneration == generation
                else { return }
                NSLog("[HDRViewer] scan index hit \(rootURL.path) items=\(snapshot.items.count)")
                self.applyScanResult(
                    ScanResult(
                        items: snapshot.items,
                        skippedCount: 0,
                        directories: snapshot.directories
                    ),
                    root: snapshot.root
                )
            }
        }

        NSLog("[HDRViewer] scan \(rootURL.path)")
        isScanning = true
        statusLabel.stringValue = L10n.t("扫描中…", "Scanning…")
        scanTask = scanner.scan(root: rootURL) { [weak self] result in
            guard let self, self.scanGeneration == generation else { return }
            self.finishScan(result, root: rootURL, generation: generation)
        }

        focusNavigationView()
    }

    private func finishScan(_ result: ScanResult, root: URL, generation: UInt64) {
        guard scanGeneration == generation else { return }
        isScanning = false
        scanTask = nil
        rememberScan(result, for: root.standardizedFileURL.path)
        lastSkippedCount = result.skippedCount
        NSLog("[HDRViewer] scan done items=\(result.items.count) skipped=\(result.skippedCount)")
        applyScanResult(result, root: root)
        if result.items.isEmpty, result.skippedCount > 0 {
            // 权限撤销等瞬时错误会产生空结果，不能覆盖已有的有效索引。
            scanIndexStore.remove(for: root)
        } else {
            scanIndexStore.scheduleSave(
                root: root,
                items: result.items,
                directories: result.directories
            )
        }
        updateStatus()
        // 网格模式下扫描会把焦点临时交给目录树，结束后归还给网格；
        // 用户若正在搜索框输入则保持现状。
        let responder = view.window?.firstResponder
        if !(responder is NSText || responder is NSTextField) {
            focusNavigationView()
        }

        // setItems 会重建目录树并回调 folderDidChange，
        // 由它恢复「上次那张」或首张；同一张图不会重复解码。

        if pendingRescan {
            pendingRescan = false
            startScan()
        }
    }

    /// 应用一次扫描结果；内容指纹与上次一致时跳过目录树、网格、胶片条的重建。
    private func applyScanResult(_ result: ScanResult, root: URL) {
        let rootKey = root.standardizedFileURL
        if appliedScanRoot == rootKey, appliedScanFingerprint == result.fingerprint {
            NSLog("[HDRViewer] scan unchanged items=\(result.items.count)")
            return
        }
        appliedScanRoot = rootKey
        appliedScanFingerprint = result.fingerprint
        browserViewController.setItems(result.items, root: root)
    }

    private func cachedScan(for key: String) -> CachedScan? {
        guard let cached = cachedScans[key] else { return nil }
        guard Date().timeIntervalSince(cached.createdAt) <= cachedScanTTL else {
            cachedScans.removeValue(forKey: key)
            cachedScanOrder.removeAll { $0 == key }
            return nil
        }
        return cached
    }

    private func rememberScan(_ result: ScanResult, for key: String) {
        cachedScans[key] = CachedScan(result: result, createdAt: Date())
        cachedScanOrder.removeAll { $0 == key }
        cachedScanOrder.append(key)
        while cachedScanOrder.count > cachedScanLimit {
            let oldest = cachedScanOrder.removeFirst()
            cachedScans.removeValue(forKey: oldest)
        }
    }

    /// 刷新工具栏张数。
    ///
    /// 显示的是「当前选中目录的直接图片数」，与网格头部一致；
    /// 不是整个扫描根目录的递归总数——那是 `browserViewController.allItems`，
    /// 包含所有子目录，会让用户看到比当前文件夹多得多的数字。
    private func updateStatus() {
        if isSlideshowActive {
            updateSlideshowStatus()
            return
        }
        let suffix = lastSkippedCount > 0 ? L10n.skipped(lastSkippedCount) : ""
        let total = currentFolderItems.count
        if let current = currentImage,
           let index = currentFolderItems.firstIndex(where: { $0.isSameFile(as: current) }) {
            statusLabel.stringValue = L10n.photoPosition(index + 1, total: total) + suffix
        } else {
            statusLabel.stringValue = L10n.photos(total) + suffix
        }
    }

    /// 换图 / 排序后同步工具栏位置与胶片条副标题。
    private func refreshPositionDisplays() {
        updateStatus()
        filmstripViewController.refreshPosition()
    }

    /// 在状态栏短暂显示提示，几秒后恢复成张数。
    private func showTransientStatus(_ text: String) {
        statusResetWorkItem?.cancel()
        statusLabel.stringValue = text

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.isSlideshowActive {
                self.updateSlideshowStatus()
            } else {
                self.updateStatus()
            }
        }
        statusResetWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: workItem)
    }

    private func handleFolderChange(_ change: FolderChange) {
        guard let rootURL else { return }

        if change.needsFullRescan {
            NSLog("[HDRViewer] FSEvents full rescan events=\(change.paths.count)")
            if isScanning {
                pendingRescan = true
            } else {
                startScan()
            }
            return
        }

        // 扫描过程中列表还是半成品，先记账，等这次扫描结束再重扫。
        guard !isScanning else {
            pendingRescan = true
            return
        }

        scanGeneration &+= 1
        let generation = scanGeneration
        NSLog("[HDRViewer] FSEvents diff events=\(change.paths.count)")

        scanner.diff(paths: change.paths, root: rootURL) { [weak self] diff in
            guard let self, self.scanGeneration == generation else { return }
            self.apply(diff)
        }
    }

    /// 用 diff 结果更新列表，只有当前查看的文件内容变化时才重新解码。
    private func apply(_ diff: FolderDiff) {
        guard let rootURL else { return }
        let currentItems = browserViewController.allItems
        let result = FolderItemMerger.merge(diff, into: currentItems)
        guard result.items != currentItems else { return }

        stopSlideshow()
        NSLog("[HDRViewer] diff applied items=\(result.items.count) removals=\(diff.removals.count) prefixes=\(diff.removedDirectoryPrefixes.count) moves=\(diff.moves.count) upserts=\(diff.upserts.count)")

        let applied = browserViewController.applyDiff(
            result.items,
            changedURLs: result.changedURLs,
            root: rootURL
        )
        let scan = ScanResult(items: result.items, skippedCount: lastSkippedCount)
        rememberScan(scan, for: rootURL.standardizedFileURL.path)
        appliedScanRoot = rootURL.standardizedFileURL
        // 只有目录树确实吃下了新列表，指纹才可信；否则让下次全量扫描重建。
        appliedScanFingerprint = applied ? scan.fingerprint : nil
        if applied {
            // 增量更新后同步写回索引，避免长会话里索引一直停留在上次全量扫描。
            scanner.currentDirectoryStamps { [weak self] stamps in
                self?.scanIndexStore.scheduleSave(
                    root: rootURL,
                    items: result.items,
                    directories: stamps
                )
            }
        }
        updateStatus()
    }

    // MARK: - 目录与图像切换

    /// 目录树选中变化：胶片条换一组图，并回到该目录上次查看的那张。
    private func folderDidChange(_ url: URL, images: [ImageItem], descendantCount: Int) {
        stopSlideshow()
        // 记录重建前的排序与当前图：重扫后当前图消失（删除/移走）时，
        // 用它按胶片条/网格的排序取相邻项，而不是落到目录记忆的索引位置。
        let previousOrder = currentFolderItems
        let previousItem = currentImage
        currentFolderURL = url
        currentFolderItems = images

        let name = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
        let emptyHint = descendantCount > 0
            ? L10n.t(
                "本目录没有直接图片，\(descendantCount) 张在子目录",
                "No direct images here; \(descendantCount) image\(descendantCount == 1 ? "" : "s") in subfolders"
            )
            : L10n.t("这个目录没有图片", "No images in this folder")
        currentFolderDisplayName = name
        currentFolderEmptyHint = emptyHint

        contentContainer.setFilmstripAvailable(!images.isEmpty)

        // 打开单张文件时优先选中它；文件打不开/不在扫描结果里才回退到目录记忆。
        var preferred: ImageItem?
        if let target = pendingOpenImageURL {
            preferred = images.first {
                $0.url.resolvingSymlinksInPath().standardizedFileURL == target
            }
            pendingOpenImageURL = nil
            if preferred == nil {
                showTransientStatus(L10n.t(
                    "没有在文件夹中找到：\(target.lastPathComponent)",
                    "Could not find in folder: \(target.lastPathComponent)"
                ))
            }
        }
        // 当前图还在新列表里就保持不动；消失（删除/移走）则按原顺序取相邻项。
        if preferred == nil, let previousItem {
            preferred = images.first { $0.isSameFile(as: previousItem) }
                ?? neighborItem(of: previousItem, in: previousOrder, presentIn: images)
        }
        if preferred == nil {
            preferred = folderMemory.preferredImage(in: url, from: images)
        }

        // 网格先按当前排序偏好排出顺序，胶片条和单张模式的前后导航共用这份顺序。
        isApplyingFolderChange = true
        gridViewController.configure(
            folderName: name,
            folderURL: url,
            images: images,
            selected: preferred,
            emptyHint: emptyHint
        )
        isApplyingFolderChange = false

        let ordered = gridViewController.orderedImages.isEmpty && !images.isEmpty
            ? images
            : gridViewController.orderedImages
        currentFolderItems = ordered
        filmstripViewController.setSort(
            key: gridViewController.currentSortKey,
            ascending: gridViewController.currentSortAscending
        )
        filmstripViewController.setSortControlsVisible(viewMode == .loupe)
        filmstripViewController.configure(
            folderName: name,
            images: ordered,
            selected: preferred,
            emptyHint: emptyHint
        )
        // 切换目录后工具栏张数要跟着变（当前目录的直接图片数）。
        updateStatus()

        guard let preferred else {
            clearCurrentImage()
            imageViewController.showMessage(emptyHint)
            return
        }

        showImage(preferred)
    }

    /// 当前图从列表里消失后，按删除前的排序找相邻项：先往后找，末尾再往前退。
    /// 只在候选仍存在于新列表时采用，避免跨目录切换时误选到别的目录的图片。
    private func neighborItem(
        of item: ImageItem,
        in previousOrder: [ImageItem],
        presentIn images: [ImageItem]
    ) -> ImageItem? {
        guard let index = previousOrder.firstIndex(where: { $0.isSameFile(as: item) }) else {
            return nil
        }
        if index + 1 < previousOrder.count {
            for candidate in previousOrder[(index + 1)...] {
                if let match = images.first(where: { $0.isSameFile(as: candidate) }) {
                    return match
                }
            }
        }
        if index > 0 {
            for candidate in previousOrder[..<index].reversed() {
                if let match = images.first(where: { $0.isSameFile(as: candidate) }) {
                    return match
                }
            }
        }
        return nil
    }

    /// 网格排序变化（排序键、方向或拍摄时间解析完成）：同步胶片条与前后导航顺序。
    private func gridOrderDidChange(_ ordered: [ImageItem]) {
        guard !isApplyingFolderChange,
              !isScanning,
              !ordered.isEmpty,
              ordered != currentFolderItems
        else { return }

        if !Self.sameImageSet(currentFolderItems, ordered) {
            stopSlideshow()
        }
        currentFolderItems = ordered
        // 胶片条被隐藏/折叠时先记账，等它重新可见再一次性配置，省掉不可见的重载。
        if contentContainer.isFilmstripHidden || contentContainer.isFilmstripCollapsed {
            filmstripViewController.markDataStale()
        } else {
            filmstripViewController.configure(
                folderName: currentFolderDisplayName,
                images: ordered,
                selected: currentImage ?? filmstripViewController.currentItem,
                emptyHint: currentFolderEmptyHint
            )
        }
        if let currentImage {
            // 幻灯片进行中保持播放列表的预取顺序，避免排序日期回填后打乱预热。
            decode.updateCurrentItem(
                currentImage,
                images: slideshowPlaylist?.items ?? ordered
            )
        }
        updateStatus()
    }

    /// 两批图片是否同一组文件（与顺序无关）：只建一个 Set，避免每次排序变化都建两个。
    private static func sameImageSet(_ lhs: [ImageItem], _ rhs: [ImageItem]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        let paths = Set(lhs.map(\.url.path))
        return rhs.allSatisfy { paths.contains($0.url.path) }
    }

    /// 胶片条重新可见时补齐隐藏期间的数据变化。
    private func configureFilmstripFromCurrentState() {
        filmstripViewController.configure(
            folderName: currentFolderDisplayName,
            images: currentFolderItems,
            selected: currentImage ?? filmstripViewController.currentItem,
            emptyHint: currentFolderEmptyHint
        )
    }

    /// 显示一张图：同一张不重复解码，改名只更新路径，其余交给解码编排器。
    private func showImage(_ item: ImageItem, playlist: [ImageItem]? = nil) {
        let images = playlist ?? currentFolderItems
        if let current = currentImage {
            if item.url == current.url, item.modificationDate == current.modificationDate {
                selectInBrowsers(item)
                refreshPositionDisplays()
                return
            }
            if item.isSameFile(as: current), item.modificationDate == current.modificationDate {
                // 只是改名/移动，画面不变
                decode.updateCurrentItem(item, images: images)
                remember(item)
                selectInBrowsers(item)
                imageViewController.updateFileName(item.displayPath)
                metadataPanel.updateFileName(item.displayPath, fileURL: item.url)
                refreshPositionDisplays()
                return
            }
        }

        if currentImage?.isSameFile(as: item) != true {
            currentImageIsProxy = false
            lastDisplayedItem = nil
        }
        remember(item)
        selectInBrowsers(item)
        if slideshowPlaylist != nil,
           !currentFolderItems.contains(where: { $0.isSameFile(as: item) }) {
            filmstripViewController.clearSelection()
            gridViewController.clearSelection()
        }
        if !isAdvancingSlideshow, var playlist = slideshowPlaylist {
            if playlist.seek(to: item) {
                slideshowPlaylist = playlist
                scheduleSlideshowTimer()
                onSlideshowStateChange?()
            } else {
                stopSlideshow()
            }
        }
        updateBackdrop(for: item)
        decode.begin(item: item, images: images)
        refreshPositionDisplays()
    }

    /// 同步胶片条与网格的选中；两者共用同一份图片列表和选中语义。
    /// 网格多选时，若目标图已在选中集里就只更新主项，不折叠其余选中，
    /// 否则每次点选都会被这次同步打回单选。
    private func selectInBrowsers(_ item: ImageItem, notify: Bool = false) {
        filmstripViewController.select(item: item, notify: notify)
        gridViewController.ensureSelected(item)
    }

    /// 换图时刷新窗口底图；先到的主线程回调用 token 丢掉过期结果。
    ///
    /// 底图会被高斯模糊再铺满窗口，分辨率需求很低；这里刻意复用胶片条的
    /// 160 px 档位，让当前图在胶片条已解码时直接命中内存，避免每张图多一次
    /// 320 px 的独立解码与磁盘条目。
    private func updateBackdrop(for item: ImageItem?, animated: Bool = true) {
        backdropToken &+= 1
        let token = backdropToken
        guard let item else {
            backdropView.setImage(nil)
            return
        }
        thumbnailProvider.thumbnail(for: item, maxPixelSize: 160) { [weak self] image in
            guard let self, self.backdropToken == token else { return }
            self.backdropView.setImage(
                image,
                rotationQuarterTurns: self.adjustmentStore.rotation(for: item),
                animated: animated
            )
        }
    }

    private func remember(_ item: ImageItem) {
        guard let folder = currentFolderURL else { return }
        folderMemory.remember(item, in: folder, images: currentFolderItems)
    }

    /// 应用退出前把目录记忆写盘；窗口或控制器提前释放时也不会丢最后一次选择。
    func flushFolderMemory() {
        folderMemory.flush()
    }

    // MARK: - 文件右键菜单 / 保存

    private func imageContextMenu(for item: ImageItem) -> NSMenu {
        let menu = NSMenu()
        if viewMode == .grid {
            menu.addItem(contextItem(
                title: L10n.t("在单张视图打开", "Open in Loupe"),
                action: #selector(openImageFromContextMenu(_:)),
                item: item
            ))
            menu.addItem(.separator())
        } else {
            let gridItem = NSMenuItem(
                title: L10n.t("切换到网格模式", "Switch to Grid Mode"),
                action: #selector(showGridFromContextMenu(_:)),
                keyEquivalent: ""
            )
            gridItem.target = self
            menu.addItem(gridItem)
            menu.addItem(.separator())
        }
        let rotateLeftItem = contextItem(
            title: L10n.t("向左旋转", "Rotate Left"),
            action: #selector(rotateImageLeftFromContextMenu(_:)),
            item: item
        )
        let rotateRightItem = contextItem(
            title: L10n.t("向右旋转", "Rotate Right"),
            action: #selector(rotateImageRightFromContextMenu(_:)),
            item: item
        )
        menu.addItem(rotateLeftItem)
        menu.addItem(rotateRightItem)
        menu.addItem(.separator())

        let copyImageItem = contextItem(
            title: L10n.t("复制图像", "Copy Image"),
            action: #selector(copyImage(_:)),
            item: item
        )
        copyImageItem.isEnabled = currentImage?.isSameFile(as: item) == true
        menu.addItem(copyImageItem)
        menu.addItem(contextItem(
            title: L10n.t("复制文件", "Copy File"),
            action: #selector(copyFile(_:)),
            item: item
        ))
        menu.addItem(contextItem(
            title: L10n.t("复制文件名", "Copy File Name"),
            action: #selector(copyFileName(_:)),
            item: item
        ))
        menu.addItem(contextItem(
            title: L10n.t("复制路径", "Copy Path"),
            action: #selector(copyFilePath(_:)),
            item: item
        ))
        menu.addItem(contextItem(
            title: L10n.t("在 Finder 中显示", "Reveal in Finder"),
            action: #selector(revealInFinder(_:)),
            item: item
        ))
        menu.addItem(.separator())

        let saveItem = contextItem(
            title: L10n.t("另存为…", "Save As…"),
            action: #selector(saveImageFromContextMenu(_:)),
            item: item
        )
        saveItem.isEnabled = currentImage?.isSameFile(as: item) == true
        menu.addItem(saveItem)
        let replaceItem = contextItem(
            title: L10n.t("另存为并删除原图…", "Save As and Delete Original…"),
            action: #selector(saveImageAndDeleteOriginalFromContextMenu(_:)),
            item: item
        )
        replaceItem.isEnabled = currentImage?.isSameFile(as: item) == true
        menu.addItem(replaceItem)
        let targets = items(for: item)
        menu.addItem(contextItem(
            title: targets.count > 1
                ? L10n.t("将 \(targets.count) 张移到废纸篓…", "Move \(targets.count) Images to Trash…")
                : L10n.t("移到废纸篓…", "Move to Trash…"),
            action: #selector(deleteImage(_:)),
            item: item
        ))
        return menu
    }

    private func contextItem(title: String, action: Selector, item: ImageItem) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: "")
        menuItem.target = self
        menuItem.representedObject = item
        return menuItem
    }

    private func item(from sender: NSMenuItem) -> ImageItem? {
        sender.representedObject as? ImageItem
    }

    @objc private func openImageFromContextMenu(_ sender: NSMenuItem) {
        guard let item = item(from: sender) else { return }
        setViewMode(.loupe)
        showImage(item)
    }

    @objc private func showGridFromContextMenu(_ sender: NSMenuItem) {
        setViewMode(.grid)
    }

    @objc private func copyImage(_ sender: NSMenuItem) {
        copyCurrentImageToPasteboard()
    }

    @objc private func rotateImageLeftFromContextMenu(_ sender: NSMenuItem) {
        guard let item = item(from: sender) else { return }
        rotate(item, by: -1)
    }

    @objc private func rotateImageRightFromContextMenu(_ sender: NSMenuItem) {
        guard let item = item(from: sender) else { return }
        rotate(item, by: 1)
    }

    @objc private func copyFile(_ sender: NSMenuItem) {
        guard let item = item(from: sender) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([item.url as NSURL])
    }

    @objc private func copyFileName(_ sender: NSMenuItem) {
        guard let item = item(from: sender) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.url.lastPathComponent, forType: .string)
    }

    @objc private func copyFilePath(_ sender: NSMenuItem) {
        guard let item = item(from: sender) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.url.path, forType: .string)
    }

    /// 把当前画面的调整/HDR 结果转成 SDR PNG 放到剪贴板；PNG 是先经
    /// ImageExportService 导出再读取，确保和保存的文件使用同一套色彩数学。
    func copyCurrentImageToPasteboard() {
        guard currentImage != nil else { return }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("HDRViewerClipboard-\(UUID().uuidString)")
            .appendingPathExtension("png")
        showTransientStatus(L10n.t("正在复制图像…", "Copying image…"))
        imageViewController.exportCurrentImage(to: tempURL, format: .sdrPNG) { [weak self] result in
            guard let self else { return }
            defer { try? FileManager.default.removeItem(at: tempURL) }
            switch result {
            case .success:
                guard let data = try? Data(contentsOf: tempURL) else {
                    self.showTransientStatus(L10n.t("复制图像失败", "Copy image failed"))
                    return
                }
                NSPasteboard.general.clearContents()
                guard NSPasteboard.general.setData(data, forType: .png) else {
                    self.showTransientStatus(L10n.t("复制图像失败", "Copy image failed"))
                    return
                }
                self.showTransientStatus(L10n.t("已复制图像", "Copied image"))
            case .failure(let error):
                let alert = NSAlert()
                alert.messageText = L10n.t("复制图像失败", "Copy Image Failed")
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .warning
                alert.runModal()
            }
        }
    }

    @objc private func revealInFinder(_ sender: NSMenuItem) {
        guard let item = item(from: sender) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    @objc private func saveImageFromContextMenu(_ sender: NSMenuItem) {
        saveCurrentImage(deleteOriginal: false)
    }

    @objc private func saveImageAndDeleteOriginalFromContextMenu(_ sender: NSMenuItem) {
        saveCurrentImage(deleteOriginal: true)
    }

    func saveCurrentImageAndDeleteOriginal() {
        saveCurrentImage(deleteOriginal: true)
    }

    @objc private func deleteImage(_ sender: NSMenuItem) {
        guard let item = item(from: sender) else { return }
        confirmTrash(items(for: item))
    }

    /// 菜单 / 快捷键入口：把当前显示的图片移到废纸篓。
    /// 网格里有多选时，整组一起删。
    func deleteCurrentImage() {
        if viewMode == .grid {
            let selected = gridSelectedItems
            guard !selected.isEmpty else { return }
            confirmTrash(selected)
            return
        }
        guard let item = currentImage else { return }
        confirmTrash([item])
    }

    /// 右键菜单作用对象：点在已选中的项上时操作整组选中，否则只操作这一张。
    private func items(for item: ImageItem) -> [ImageItem] {
        guard viewMode == .grid, gridViewController.selectionContains(item) else {
            return [item]
        }
        let selected = gridSelectedItems
        return selected.isEmpty ? [item] : selected
    }

    /// 删除确认与执行；右键菜单、菜单栏和 ⌘⌫ 共用，支持一次删除多张。
    private func confirmTrash(_ items: [ImageItem]) {
        guard !items.isEmpty else { return }
        let alert = NSAlert()
        if items.count == 1, let item = items.first {
            alert.messageText = L10n.t("移到废纸篓？", "Move to Trash?")
            alert.informativeText = L10n.t(
                "将「\(item.url.lastPathComponent)」移到废纸篓。",
                "Move “\(item.url.lastPathComponent)” to the Trash."
            )
        } else {
            alert.messageText = L10n.t(
                "将 \(items.count) 张图片移到废纸篓？",
                "Move \(items.count) Images to the Trash?"
            )
            alert.informativeText = L10n.t(
                "选中的 \(items.count) 张图片都会被移到废纸篓，可从废纸篓恢复。",
                "All \(items.count) selected images will be moved to the Trash and can be recovered from it."
            )
        }
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.t("移到废纸篓", "Move to Trash"))
        alert.addButton(withTitle: L10n.t("取消", "Cancel"))

        let performDelete = { [weak self] in
            guard let self else { return }
            let deleted = self.trash(items)
            guard !deleted.isEmpty else { return }
            self.showTransientStatus(deleted.count == 1
                ? L10n.t("已移到废纸篓", "Moved to Trash")
                : L10n.t("已将 \(deleted.count) 张移到废纸篓", "Moved \(deleted.count) images to Trash"))
            self.applyDeletions(deleted)
        }

        if let window = view.window {
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn { performDelete() }
            }
        } else if alert.runModal() == .alertFirstButtonReturn {
            performDelete()
        }
    }

    /// 批量移到废纸篓；单张失败不打断其余项，返回成功删除的条目。
    private func trash(_ items: [ImageItem]) -> [ImageItem] {
        var deleted: [ImageItem] = []
        for item in items {
            if moveToTrash(item, failureTitle: L10n.t("无法删除文件", "Could not delete file")) {
                deleted.append(item)
            }
        }
        return deleted
    }

    /// 删除后按 URL 做增量更新，避免整棵目录树全量重扫和随后的 FSEvents 二次扫描。
    private func applyDeletions(_ items: [ImageItem]) {
        var diff = FolderDiff()
        diff.removals = Set(items.map(\.url))
        apply(diff)
    }

    /// 移到废纸篓并清掉该图的调整记录；失败时弹窗。返回是否成功。
    @discardableResult
    private func moveToTrash(_ item: ImageItem, failureTitle: String) -> Bool {
        do {
            try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
            adjustmentStore.remove(for: item)
            return true
        } catch {
            let errorAlert = NSAlert()
            errorAlert.messageText = failureTitle
            errorAlert.informativeText = error.localizedDescription
            errorAlert.alertStyle = .warning
            errorAlert.runModal()
            return false
        }
    }

    #if DEBUG
    /// 调试用：把当前图移到废纸篓（跳过确认弹窗），走与右键菜单相同的删除流程。
    func debugTrashCurrentImage() {
        guard let item = currentImage else { return }
        guard moveToTrash(
            item,
            failureTitle: L10n.t("无法删除文件", "Could not delete file")
        ) else { return }
        showTransientStatus(L10n.t("已移到废纸篓", "Moved to Trash"))
        applyDeletions([item])
    }
    #endif

    /// 保存当前正在显示的图片，包括调整和 SDR→HDR gain map。
    /// `deleteOriginal` 在成功保存副本后询问是否把原图移到废纸篓。
    func saveCurrentImage(deleteOriginal: Bool = false) {
        guard let item = currentImage, let window = view.window else { return }
        let panel = NSSavePanel()
        panel.title = deleteOriginal
            ? L10n.t("另存为并删除原图", "Save As and Delete Original")
            : L10n.t("另存为", "Save As")
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [.png, .jpeg]

        let hasHDR = imageViewController.hasSDRToHDRGainMap || imageViewController.isHDRSource
        let formats: [ImageExportFormat] = [.hdrPNG, .sdrPNG, .sdrJPEG]
        let defaultFormat: ImageExportFormat = hasHDR ? .hdrPNG : .sdrPNG
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 190, height: 24), pullsDown: false)
        popup.addItems(withTitles: formats.map(\.displayName))
        popup.selectItem(at: formats.firstIndex(of: defaultFormat) ?? 0)

        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 250, height: 32))
        let label = NSTextField(labelWithString: L10n.t("格式", "Format"))
        label.frame = NSRect(x: 0, y: 8, width: 40, height: 18)
        label.font = .systemFont(ofSize: 11)
        popup.frame = NSRect(x: 44, y: 3, width: 200, height: 24)
        accessory.addSubview(label)
        accessory.addSubview(popup)
        panel.accessoryView = accessory

        let baseName = item.url.deletingPathExtension().lastPathComponent
        panel.nameFieldStringValue = "\(baseName)-edited.\(defaultFormat.fileExtension)"

        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, var url = panel.url, let self else { return }
            let format = formats[max(0, min(popup.indexOfSelectedItem, formats.count - 1))]
            if url.pathExtension.lowercased() != format.fileExtension {
                url = url.deletingPathExtension().appendingPathExtension(format.fileExtension)
            }
            if deleteOriginal,
               url.resolvingSymlinksInPath().standardizedFileURL
                    == item.url.resolvingSymlinksInPath().standardizedFileURL {
                let alert = NSAlert()
                alert.messageText = L10n.t("请选择不同的保存位置", "Choose a Different Location")
                alert.informativeText = L10n.t(
                    "“另存为并删除原图”不能覆盖原图路径；请先把副本保存到其他文件，再删除原图。",
                    "“Save As and Delete Original” cannot overwrite the original path. Save the copy to another file first."
                )
                alert.alertStyle = .warning
                alert.runModal()
                return
            }
            self.showTransientStatus(L10n.t("正在保存…", "Saving…"))
            self.imageViewController.exportCurrentImage(to: url, format: format) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success:
                    self.showTransientStatus(L10n.t("已保存 \(url.lastPathComponent)", "Saved \(url.lastPathComponent)"))
                    if deleteOriginal {
                        self.confirmDeleteOriginal(item: item, savedURL: url)
                    }
                case .failure(let error):
                    let alert = NSAlert()
                    alert.messageText = L10n.t("保存失败", "Save Failed")
                    alert.informativeText = error.localizedDescription
                    alert.alertStyle = .warning
                    alert.runModal()
                }
            }
        }
    }

    private func confirmDeleteOriginal(item: ImageItem, savedURL: URL) {
        let original = item.url.resolvingSymlinksInPath().standardizedFileURL
        let saved = savedURL.resolvingSymlinksInPath().standardizedFileURL
        guard original != saved else {
            let alert = NSAlert()
            alert.messageText = L10n.t("原图未被删除", "Original Was Not Deleted")
            alert.informativeText = L10n.t(
                "新文件保存到了原图路径；为避免误删刚保存的文件，已保留原图。",
                "The new file was saved over the original path, so the original was kept to avoid deleting the new file."
            )
            alert.alertStyle = .warning
            alert.runModal()
            return
        }

        let alert = NSAlert()
        alert.messageText = L10n.t("保存完成，删除原图？", "Saved. Delete the original?")
        alert.informativeText = L10n.t(
            "新文件：\(savedURL.lastPathComponent)\n原图：\(item.url.lastPathComponent)\n删除后可在废纸篓中恢复。",
            "New file: \(savedURL.lastPathComponent)\nOriginal: \(item.url.lastPathComponent)\nIt can be recovered from the Trash."
        )
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.t("移到废纸篓", "Move to Trash"))
        alert.addButton(withTitle: L10n.t("保留原图", "Keep Original"))

        let delete = { [weak self] in
            guard let self, let rootURL = self.rootURL else { return }
            guard self.moveToTrash(
                item,
                failureTitle: L10n.t("无法删除原图", "Could Not Delete Original")
            ) else { return }
            self.showTransientStatus(L10n.t("已删除原图", "Original deleted"))
            // 新文件与删除的原图一起走增量：保存到当前目录时立即出现，不触发全量重扫。
            self.scanner.diff(paths: [savedURL.path, item.url.path], root: rootURL) { [weak self] diff in
                self?.apply(diff)
            }
        }

        if let window = view.window {
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn { delete() }
            }
        } else if alert.runModal() == .alertFirstButtonReturn {
            delete()
        }
    }

    private func setSDRToHDREnabled(_ enabled: Bool) {
        sdrToHDR.setEnabled(enabled)
        if enabled {
            // 已经解码到内存的邻图不会再走 ImageLoader 的预取完成回调，
            // 这里主动触发一次，让它们也补上 SDR→HDR gain map。
            decode.prefetchNeighbors()
        }
        updateSDRToHDRControl()
    }

    private func setSDRToHDRStrength(_ strength: Float) {
        sdrToHDR.setStrength(strength)
        imageViewController.setSDRToHDRStrength(strength)
        updateSDRToHDRControl()
    }

    func setImagePrefetchEnabled(_ enabled: Bool) {
        PrefetchPreferences.imagePrefetchEnabled = enabled
        if enabled {
            decode.prefetchNeighbors()
        } else {
            decode.cancelPrefetch()
        }
        showTransientStatus(
            enabled
                ? L10n.t("图片预取开启", "Image prefetch enabled")
                : L10n.t("图片预取关闭", "Image prefetch disabled")
        )
    }

    func setSDRToHDRPrefetchEnabled(_ enabled: Bool) {
        PrefetchPreferences.sdrToHDRPrefetchEnabled = enabled
        if enabled {
            decode.prefetchNeighbors()
        } else {
            sdrToHDR.cancelPrefetch()
        }
        showTransientStatus(
            enabled
                ? L10n.t("AI HDR 邻图预取开启", "AI HDR neighbor prefetch enabled")
                : L10n.t("AI HDR 邻图预取关闭", "AI HDR neighbor prefetch disabled")
        )
    }

    func clearSDRToHDRCache() {
        sdrToHDR.cancelPrefetch(trimCache: true)
        showTransientStatus(L10n.t("已清理 AI HDR gain map 缓存", "AI HDR gain map cache cleared"))
    }

    func setAutoPausePrefetch(_ enabled: Bool) {
        PrefetchPreferences.autoPauseOnMemoryPressure = enabled
        if !enabled {
            // 关闭自动策略后，如果当前已经处于压力状态，允许下一次切图重新预取。
            decode.prefetchNeighbors()
        } else if MemoryPressureMonitor.shared.level != .normal {
            decode.cancelPrefetch()
            sdrToHDR.cancelPrefetch(trimCache: MemoryPressureMonitor.shared.level == .critical)
        }
        showTransientStatus(
            enabled
                ? L10n.t("内存压力时暂停预取：开启", "Pause prefetch under memory pressure: on")
                : L10n.t("内存压力时暂停预取：关闭", "Pause prefetch under memory pressure: off")
        )
    }

    private func updateSDRToHDRControl() {
        let available = (currentLoadedImage.map {
            SDRToHDRController.supports($0)
        } ?? false) && sdrToHDR.isAvailable
        let status: String?
        switch sdrToHDR.state {
        case .unavailable:
            status = L10n.t("当前图片不支持", "Not available")
        case .idle:
            status = sdrToHDR.isEnabled ? nil : L10n.t("关闭", "Off")
        case .processing:
            status = L10n.t("生成中…", "Generating…")
        case .ready:
            status = L10n.t("已生成", "Ready")
        case .failed:
            status = L10n.t("失败", "Failed")
        }
        metadataPanel.updateSDRToHDR(
            available: available && sdrToHDR.isAvailable,
            isHDRSource: currentLoadedImage.map { $0.metadata.isRAW || $0.metadata.contentHeadroom > 1.01 } ?? false,
            enabled: sdrToHDR.isEnabled,
            strength: sdrToHDR.strength,
            status: status
        )

        let percent = Int((sdrToHDR.strength * 100).rounded())
        let metrics = sdrToHDR.lastInferenceMetrics
        let tier = metrics.map { "GMNet \($0.tier)" } ?? "GMNet"
        let timingDetails = sdrToHDRTimingDetails(
            metrics,
            wallDuration: sdrToHDR.lastInferenceDuration
        )
        var debugInfo: String
        switch sdrToHDR.state {
        case .ready:
            if sdrToHDR.lastInferenceWasCacheHit {
                let first = String(
                    format: "%.2fs",
                    sdrToHDR.lastInferenceDuration ?? metrics?.totalDuration ?? 0
                )
                debugInfo = "AI HDR  \(percent)%  ·  \(L10n.t("缓存命中", "cache hit"))  ·  \(L10n.t("首次", "first")) \(first)  ·  \(tier)"
            } else if let duration = sdrToHDR.lastInferenceDuration {
                debugInfo = String(
                    format: "AI HDR  %.2fs  ·  %d%%  ·  %@",
                    duration,
                    percent,
                    tier
                )
            } else {
                debugInfo = "AI HDR  \(percent)%  ·  \(L10n.t("就绪", "ready"))  ·  \(tier)"
            }
            if !timingDetails.isEmpty {
                debugInfo += "\n" + timingDetails
            }
        case .processing:
            debugInfo = "AI HDR  \(L10n.t("生成中", "processing"))  ·  \(percent)%"
        case .failed:
            debugInfo = "AI HDR  \(L10n.t("失败", "failed"))  ·  \(percent)%"
        case .unavailable:
            debugInfo = "AI HDR  \(L10n.t("当前图片不支持", "unavailable"))"
        case .idle:
            debugInfo = "AI HDR  \(L10n.t("关闭", "off"))"
        }
        imageViewController.setSDRToHDRDebugInfo(debugInfo)
        imageViewController.setSDRToHDRProcessing(sdrToHDR.state == .processing)
    }

    /// HUD 里的推理分阶段耗时；缓存命中时来自缓存中保留的首次结果。
    private func sdrToHDRTimingDetails(
        _ metrics: SDRToHDRInferenceMetrics?,
        wallDuration: TimeInterval?
    ) -> String {
        guard let metrics else { return "" }
        let wall = wallDuration ?? metrics.totalDuration
        let queue = max(0, wall - metrics.totalDuration)
        let summary = String(
            format: L10n.t(
                "执行 %.3fs  ·  排队 %.3fs  ·  推理 %.3fs",
                "exec %.3fs  ·  queue %.3fs  ·  predict %.3fs"
            ),
            metrics.totalDuration,
            queue,
            metrics.predictionDuration
        )
        let phases = String(
            format: L10n.t(
                "渲染 %.3fs  ·  填数 %.3fs  ·  后处理 %.3fs",
                "render %.3fs  ·  fill %.3fs  ·  post %.3fs"
            ),
            metrics.renderDuration,
            metrics.fillDuration,
            metrics.postprocessDuration
        )
        let sizes = String(
            format: L10n.t(
                "图像 %d×%d → 内容 %d×%d  ·  输入 %d×%d",
                "image %d×%d → content %d×%d  ·  input %d×%d"
            ),
            metrics.imageWidth,
            metrics.imageHeight,
            metrics.contentWidth,
            metrics.contentHeight,
            metrics.tier,
            metrics.tier
        )
        return summary + "\n" + phases + "\n" + sizes
    }

    /// 清空当前图像，并作废在途解码、预览和底图回调。
    private func clearCurrentImage() {
        stopSlideshow()
        decode.clear()
        sdrToHDR.clear()
        currentLoadedImage = nil
        imageViewController.clear()
        metadataPanel.clear()
        metadataPanel.updateAdjustments(.identity)
        metadataPanel.updateRawEDR(isRaw: false, amount: 0, measuredHeadroom: nil)
        rawEDRReloadWorkItem?.cancel()
        rawEDRReloadWorkItem = nil
        updateSDRToHDRControl()
        updateInspectorZoom()
        updateBackdrop(for: nil)
    }
}
