import AppKit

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
    private let loader = ImageLoader()
    private let previewProvider = PreviewProvider()
    private var previewToken: UInt64 = 0
    private var loadWorkItem: DispatchWorkItem?
    private var loadingWorkItem: DispatchWorkItem?
    private var lastRequestedURL: URL?
    private var prefetchDirection = 1
    private let recentFolders = RecentFoldersStore()
    private let folderWatcher = FolderWatcher()
    private var sidebarSplitItem: NSSplitViewItem?
    private var inspectorSplitItem: NSSplitViewItem?
    private var splitViewController: MainSplitViewController?
    private var lastExpandedSidebarWidth: CGFloat = 300
    private var sidebarDragStartPosition: CGFloat = 0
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
    private let folderMemory = FolderMemory()
    private var currentFolderURL: URL?
    private var currentFolderItems: [ImageItem] = []
    private var currentImage: ImageItem?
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
    private var pendingRescan = false
    private var lastSkippedCount = 0
    private var statusResetWorkItem: DispatchWorkItem?
    private var rootURL: URL?
    /// 当前缩放百分比（renderer draw 时回传）；未加载图像时不上屏。
    private var zoomPercent: Int = 100
    private(set) var showsDebugInfo = UserDefaults.standard.object(forKey: "HDRViewer.showHUD") as? Bool ?? false

    override func loadView() {
        let root = ThemedBackgroundView()
        root.onAppearanceChange = { [weak self] in
            self?.imageViewController.refreshThemeAppearance()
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
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 88).isActive = true
        statusLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true

        // 左：全高目录树；中：预览 + 胶片条；右：信息 inspector。
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: browserViewController)
        sidebarItem.minimumThickness = 240
        sidebarItem.maximumThickness = 420
        sidebarItem.canCollapse = true
        sidebarItem.allowsFullHeightLayout = true

        let contentItem = NSSplitViewItem(viewController: contentContainer)
        contentItem.minimumThickness = 420

        let inspectorItem = NSSplitViewItem(inspectorWithViewController: metadataPanel)
        inspectorItem.minimumThickness = 260
        inspectorItem.maximumThickness = 360
        inspectorItem.canCollapse = true
        // 沿用旧「信息面板隐藏」键，升级后状态不丢。
        inspectorItem.isCollapsed = UserDefaults.standard.bool(forKey: "HDRViewer.MetadataHidden")

        let splitViewController = MainSplitViewController()
        splitViewController.splitView.isVertical = true
        splitViewController.splitView.dividerStyle = .thin
        // 结构从两栏变成三栏，换一个 autosave 键，避免恢复旧宽度。
        splitViewController.splitView.autosaveName = "HDRViewer.MainSplit.v2"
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
            sidebarEdgeHandle.widthAnchor.constraint(equalToConstant: SidebarEdgeHandleView.width)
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
            // 当前模式的导航视图：网格里继续走网格，单张时回到目录树。
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.viewMode == .grid {
                    self.gridViewController.focus()
                } else {
                    self.browserViewController.focus()
                }
            }
        }
        gridViewController.onSelectImage = { [weak self] item in
            self?.showImage(item)
        }
        gridViewController.onOpenImage = { [weak self] item in
            guard let self else { return }
            self.showImage(item)
            self.setViewMode(.loupe)
        }
        gridViewController.onExitGrid = { [weak self] in
            self?.setViewMode(.loupe)
        }
        browserViewController.onNavigateImage = { [weak self] offset in
            guard let self, self.browserViewController.selectedFolderHasImages else { return false }
            self.filmstripViewController.selectRelative(offset: offset)
            return true
        }
        browserViewController.onToggleViewMode = { [weak self] in
            self?.toggleViewMode()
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
        // 键盘导航先统一交给目录树；点击图像时把焦点还回列表。
        imageViewController.onActivate = { [weak self] in
            self?.browserViewController.focus()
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
            self.updateStatus(count: self.browserViewController.allItems.count)
        }
        imageViewController.onDoubleClickImage = { [weak self] in
            self?.toggleFitActual(persist: true)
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
        folderWatcher.stop()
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

    func openFolder(at url: URL) {
        loadViewIfNeeded()

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            NSLog("[HDRViewer] not a directory: \(url.path)")
            recentFolders.remove(url)
            return
        }

        rootURL = url
        recentFolders.add(url)
        thumbnailProvider.removeAll()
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
        item.animator().isCollapsed = !item.isCollapsed
        updateSidebarEdgeHandle()
    }

    var isSidebarCollapsed: Bool { sidebarSplitItem?.isCollapsed ?? false }

    /// 左缘命中带按下：先展开目录栏，再记录拖动起点。
    private func beginSidebarEdgeDrag() {
        guard let item = sidebarSplitItem, let splitView = splitViewController?.splitView else { return }
        isSidebarEdgeDragging = true
        // 直接赋值不带动画，拖动过程中不能再回弹。
        item.isCollapsed = false
        splitView.layoutSubtreeIfNeeded()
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
        guard let item = sidebarSplitItem, let splitView = splitViewController?.splitView else { return }
        let target = min(max(sidebarDragStartPosition + delta, item.minimumThickness), item.maximumThickness)
        splitView.setPosition(target, ofDividerAt: 0)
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

    @objc private func splitViewDidResizeSubviews(_ notification: Notification) {
        if !isSidebarCollapsed {
            let width = browserViewController.view.frame.width
            if width >= (sidebarSplitItem?.minimumThickness ?? 0) {
                lastExpandedSidebarWidth = width
            }
        }
        updateSidebarEdgeHandle()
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
    func setZoomMode(_ mode: ViewPreferences.ZoomMode, persist: Bool = true) {
        if persist { ViewPreferences.zoomMode = mode }
        imageViewController.setZoomMode(mode)
        onZoomModeChange?(mode)
    }

    /// Return 的循环切换；菜单、工具栏、G/E 统一走 `setViewMode`。
    func toggleViewMode() {
        setViewMode(viewMode == .grid ? .loupe : .grid)
    }

    /// 切换网格 / 单张。菜单、工具栏按钮和 G/E 快捷键都汇聚到这里；
    /// 进入网格时把键盘焦点交给网格，返回单张时交回目录树（沿用既有焦点模型）。
    func setViewMode(_ mode: ViewPreferences.ViewMode, persist: Bool = true) {
        if persist { ViewPreferences.viewMode = mode }
        let changed = viewMode != mode
        viewMode = mode
        contentContainer.setViewMode(mode)
        onViewModeChange?(mode)
        updateStatus(count: browserViewController.allItems.count)

        if mode == .grid {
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

    /// 图像区双击：适应 ↔ 1:1 互切；已放大（zoom ≠ 1）时先回到当前模式锚点。
    /// 双击是用户手势，持久化；调试脚本走 persist: false。
    func toggleFitActual(persist: Bool) {
        let current = imageViewController.currentZoomMode
        let target: ViewPreferences.ZoomMode
        if imageViewController.isImageZoomed {
            target = current
        } else {
            target = current == .actual ? .fit : .actual
        }
        setZoomMode(target, persist: persist)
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

        if let item = currentImage {
            loadImage(item)
        }
    }

    /// 菜单入口：调整已解码图像的内存缓存上限。
    func setMemoryCacheLimit(bytes: Int) {
        MemoryCachePreferences.set(bytes)
        loader.applyMemoryBudget()

        let effective = MemoryCachePreferences.configuredBytes
        let text = bytes == 0
            ? L10n.t("自动（\(MemoryCachePreferences.formatted(effective))）", "Auto (\(MemoryCachePreferences.formatted(effective)))")
            : MemoryCachePreferences.formatted(effective)
        showTransientStatus(L10n.t("内存缓存上限 \(text)", "Memory cache limit \(text)"))
    }

    /// 菜单入口：大图解码尺寸（0 表示全尺寸）。
    func setDecodeDimension(_ value: Int) {
        DecodePreferences.setMaxDecodeDimension(value)
        // 尺寸变了，旧缓存里的图不能再用；清掉后按新设置重新解码当前图。
        loader.applyMemoryBudget()

        let text = value > 0
            ? L10n.t("长边 ≤ \(value)", "Long edge ≤ \(value)")
            : L10n.t("全尺寸", "Full size")
        showTransientStatus(L10n.t("大图解码 \(text)", "Large image decoding \(text)"))

        if let item = currentImage {
            loadImage(item)
        }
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

    @objc func togglePlayback(_ sender: Any?) {
        imageViewController.togglePlayback()
    }

    @objc func previousFrame(_ sender: Any?) {
        imageViewController.stepFrame(by: -1)
    }

    @objc func nextFrame(_ sender: Any?) {
        imageViewController.stepFrame(by: 1)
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
    var hasOpenFolder: Bool { rootURL != nil }

    private var zenRestoreState: (sidebar: Bool, inspector: Bool, filmstrip: Bool, hud: Bool)?
    var isZenMode: Bool { zenRestoreState != nil }

    /// F：一键收起左右侧栏、胶片条和 HUD；再按恢复进入前的状态。
    func toggleZenMode() {
        guard let sidebar = sidebarSplitItem, let inspector = inspectorSplitItem else { return }

        if let restore = zenRestoreState {
            sidebar.animator().isCollapsed = restore.sidebar
            inspector.animator().isCollapsed = restore.inspector
            contentContainer.setFilmstripHidden(restore.filmstrip, persist: false)
            setHUDVisible(restore.hud, persist: false)
            zenRestoreState = nil
            updateSidebarEdgeHandle()
            return
        }

        // 两侧已经手工收起时，F 作为“全部展开”。
        if sidebar.isCollapsed, inspector.isCollapsed {
            sidebar.animator().isCollapsed = false
            inspector.animator().isCollapsed = false
            updateSidebarEdgeHandle()
            return
        }

        zenRestoreState = (
            sidebar.isCollapsed,
            inspector.isCollapsed,
            contentContainer.isFilmstripHidden,
            showsDebugInfo
        )
        sidebar.animator().isCollapsed = true
        inspector.animator().isCollapsed = true
        contentContainer.setFilmstripHidden(true, persist: false)
        setHUDVisible(false, persist: false)
        updateSidebarEdgeHandle()
    }

    /// 工具栏右侧的状态文字由 MainWindowController 装进 custom toolbar item。
    var statusToolbarView: NSView { statusLabel }

    func toggleMetadata(persist: Bool = true) {
        guard let item = inspectorSplitItem else { return }
        let collapsed = !item.isCollapsed
        item.animator().isCollapsed = collapsed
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

    private func startScan(preserveSelection: Bool = true) {
        guard let rootURL else { return }

        scanTask?.cancel()
        if preserveSelection {
            loadWorkItem?.cancel()
            loadingWorkItem?.cancel()
            loader.cancelPrefetch()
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
        }
        browserViewController.beginScanning()
        statusLabel.stringValue = L10n.t("扫描中…", "Scanning…")
        NSLog("[HDRViewer] scan \(rootURL.path)")

        isScanning = true
        scanTask = scanner.scan(root: rootURL) { [weak self] result in
            guard let self, self.scanGeneration == generation else { return }

            self.isScanning = false
            self.lastSkippedCount = result.skippedCount
            NSLog("[HDRViewer] scan done items=\(result.items.count) skipped=\(result.skippedCount)")
            self.browserViewController.setItems(result.items, root: rootURL)
            self.updateStatus(count: result.items.count)
            // 网格模式下扫描会把焦点临时交给目录树，结束后归还给网格；
            // 用户若正在搜索框输入则保持现状。
            let responder = self.view.window?.firstResponder
            if !(responder is NSText || responder is NSTextField) {
                self.focusNavigationView()
            }

            // setItems 会重建目录树并回调 folderDidChange，
            // 由它恢复「上次那张」或首张；同一张图不会重复解码。

            if self.pendingRescan {
                self.pendingRescan = false
                self.startScan()
            }
        }

        focusNavigationView()
    }

    private func updateStatus(count: Int) {
        let suffix = lastSkippedCount > 0 ? L10n.skipped(lastSkippedCount) : ""
        // 单张模式下有图像时附带缩放百分比（相对实际像素 1:1）；网格里缩放无意义。
        let zoomSuffix = currentImage != nil && viewMode == .loupe ? " · \(zoomPercent)%" : ""
        statusLabel.stringValue = L10n.photos(count) + suffix + zoomSuffix
    }

    /// 在状态栏短暂显示提示，几秒后恢复成张数。
    private func showTransientStatus(_ text: String) {
        statusResetWorkItem?.cancel()
        statusLabel.stringValue = text

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.updateStatus(count: self.browserViewController.allItems.count)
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
        guard !diff.removals.isEmpty
            || !diff.removedDirectoryPrefixes.isEmpty
            || !diff.moves.isEmpty
            || !diff.upserts.isEmpty
        else {
            return
        }

        let currentItems = browserViewController.allItems
        var itemsByURL = Dictionary(currentItems.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })

        // 目录改名：按前缀迁移已有项，内容和缩略图都沿用。
        for move in diff.moves {
            let fromPrefix = move.fromPath + "/"
            let toPrefix = move.toPath + "/"
            for (url, item) in itemsByURL.filter({ $0.key.path.hasPrefix(fromPrefix) }) {
                let suffix = String(url.path.dropFirst(fromPrefix.count))
                let newURL = URL(fileURLWithPath: toPrefix + suffix)
                let displayPath = move.displayPrefix.isEmpty
                    ? newURL.lastPathComponent
                    : move.displayPrefix + "/" + suffix
                itemsByURL.removeValue(forKey: url)
                itemsByURL[newURL] = ImageItem(
                    url: newURL,
                    displayPath: displayPath,
                    modificationDate: item.modificationDate,
                    fileID: item.fileID
                )
            }
        }

        for url in diff.removals {
            itemsByURL.removeValue(forKey: url)
        }
        if !diff.removedDirectoryPrefixes.isEmpty {
            itemsByURL = itemsByURL.filter { entry in
                !diff.removedDirectoryPrefixes.contains { entry.key.path.hasPrefix($0 + "/") }
            }
        }

        var changedURLs = Set<URL>()
        for item in diff.upserts {
            if let old = itemsByURL[item.url], old != item {
                changedURLs.insert(item.url)
            }
            itemsByURL[item.url] = item
        }

        let newItems = itemsByURL.values.sorted(by: FolderScanner.isOrderedBefore)
        guard newItems != currentItems else { return }

        NSLog("[HDRViewer] diff applied items=\(newItems.count) removals=\(diff.removals.count) prefixes=\(diff.removedDirectoryPrefixes.count) moves=\(diff.moves.count) upserts=\(diff.upserts.count)")

        browserViewController.applyDiff(newItems, changedURLs: changedURLs, root: rootURL)
        updateStatus(count: newItems.count)
    }

    // MARK: - 目录与图像切换

    /// 目录树选中变化：胶片条换一组图，并回到该目录上次查看的那张。
    private func folderDidChange(_ url: URL, images: [ImageItem], descendantCount: Int) {
        currentFolderURL = url
        currentFolderItems = images

        let name = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
        let emptyHint = descendantCount > 0
            ? L10n.t(
                "本目录没有直接图片，\(descendantCount) 张在子目录",
                "No direct images here; \(descendantCount) image\(descendantCount == 1 ? "" : "s") in subfolders"
            )
            : L10n.t("这个目录没有图片", "No images in this folder")

        contentContainer.setFilmstripAvailable(!images.isEmpty)

        let preferred = folderMemory.preferredImage(in: url, from: images)
        filmstripViewController.configure(
            folderName: name,
            images: images,
            selected: preferred,
            emptyHint: emptyHint
        )
        gridViewController.configure(
            folderName: name,
            images: images,
            selected: preferred,
            emptyHint: emptyHint
        )

        guard let preferred else {
            clearCurrentImage()
            imageViewController.showMessage(emptyHint)
            return
        }

        showImage(preferred)
    }

    /// 显示一张图：同一张不重复解码，改名只更新路径，其余走正常加载。
    private func showImage(_ item: ImageItem) {
        if let current = currentImage {
            if item.url == current.url, item.modificationDate == current.modificationDate {
                filmstripViewController.select(item: item, notify: false)
                gridViewController.select(item: item, notify: false)
                return
            }
            if let fileID = item.fileID, fileID == current.fileID,
               item.modificationDate == current.modificationDate {
                // 只是改名/移动，画面不变
                currentImage = item
                remember(item)
                filmstripViewController.select(item: item, notify: false)
                gridViewController.select(item: item, notify: false)
                imageViewController.updateFileName(item.displayPath)
                metadataPanel.updateFileName(item.displayPath, fileURL: item.url)
                return
            }
        }

        currentImage = item
        remember(item)
        filmstripViewController.select(item: item, notify: false)
        gridViewController.select(item: item, notify: false)
        updateBackdrop(for: item)
        loadImage(item)
    }

    /// 换图时刷新窗口底图；先到的主线程回调用 token 丢掉过期结果。
    private func updateBackdrop(for item: ImageItem?) {
        backdropToken &+= 1
        let token = backdropToken
        guard let item else {
            backdropView.setImage(nil)
            return
        }
        thumbnailProvider.thumbnail(for: item, maxPixelSize: 320) { [weak self] image in
            guard let self, self.backdropToken == token else { return }
            self.backdropView.setImage(image)
        }
    }

    private func remember(_ item: ImageItem) {
        guard let folder = currentFolderURL else { return }
        folderMemory.remember(item, in: folder, images: currentFolderItems)
    }

    /// 清空当前图像，并作废在途解码、预览和底图回调。
    private func clearCurrentImage() {
        loadWorkItem?.cancel()
        loadingWorkItem?.cancel()
        loader.cancelAllRequests()
        previewToken &+= 1
        currentImage = nil
        imageViewController.clear()
        metadataPanel.clear()
        updateBackdrop(for: nil)
    }

    /// 解码/预览结果是否仍属于当前图像；改名或移动后 fileID 不变也算。
    private func isCurrentImage(_ item: ImageItem) -> Bool {
        guard let current = currentImage else { return false }
        if let fileID = item.fileID, let currentFileID = current.fileID {
            return fileID == currentFileID && item.modificationDate == current.modificationDate
        }
        return item.url == current.url && item.modificationDate == current.modificationDate
    }

    private func loadImage(_ item: ImageItem) {
        loadWorkItem?.cancel()
        loadingWorkItem?.cancel()
        // 换图后旧预览回调立即失效，不能等 150ms 的加载态。
        previewToken &+= 1
        updatePrefetchDirection(for: item)

        // 内存/预取已就绪时直接出图，不显示「正在解码」。
        if let loaded = loader.takeImmediate(item: item) {
            previewToken &+= 1
            imageViewController.display(loaded, fileName: item.displayPath)
            metadataPanel.update(fileName: item.displayPath, metadata: loaded.metadata, fileURL: item.url)
            prefetchAround(item)
            return
        }

        // 小图通常 0.2 秒内解完；延迟显示加载态，避免每次切换都闪一下。
        let loadingItem = DispatchWorkItem { [weak self] in
            guard let self, self.isCurrentImage(item) else { return }
            self.imageViewController.showLoading(fileName: item.displayPath)
            self.requestPreview(for: item)
        }
        loadingWorkItem = loadingItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: loadingItem)

        // 连按方向键时只解码最后选中的那张，避免多张大图并发解码。
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.isCurrentImage(item) else { return }
            NSLog("[HDRViewer] decode \(item.url.path)")

            self.loader.load(item: item) { [weak self] result in
                guard let self, self.isCurrentImage(item) else { return }
                self.loadingWorkItem?.cancel()
                // 全图结果到达后作废还在路上的预览回调。
                self.previewToken &+= 1

                switch result {
                case .success(let loaded):
                    self.imageViewController.display(loaded, fileName: item.displayPath)
                    self.metadataPanel.update(fileName: item.displayPath, metadata: loaded.metadata, fileURL: item.url)
                case .failure(let error):
                    if case ImageLoadError.cancelled = error { return }
                    self.metadataPanel.clear()
                    self.imageViewController.showMessage(L10n.t(
                        "无法解码 \(item.displayPath)：\(error.localizedDescription)",
                        "Could not decode \(item.displayPath): \(error.localizedDescription)"
                    ))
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
        guard isCurrentImage(item) else { return }
        previewToken &+= 1
        let token = previewToken

        imageViewController.showPreview(nil)
        guard item.url.pathExtension.lowercased() == "jxl" else { return }

        previewProvider.preview(for: item, maxPixelSize: 1600) { [weak self] image in
            guard let self, self.previewToken == token else { return }
            self.imageViewController.showPreview(image)
        }
    }

    /// 预读移动方向上的 3 张，再带一张反方向；不再等待 250ms，立即开始。
    private func prefetchAround(_ item: ImageItem) {
        let items = currentFolderItems
        guard let index = items.firstIndex(where: { $0.url == item.url }) else { return }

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
        defer { lastRequestedURL = item.url }
        guard let previous = lastRequestedURL, previous != item.url else { return }

        let items = currentFolderItems
        guard let oldIndex = items.firstIndex(where: { $0.url == previous }),
              let newIndex = items.firstIndex(where: { $0.url == item.url })
        else { return }
        prefetchDirection = newIndex >= oldIndex ? 1 : -1
    }
}
