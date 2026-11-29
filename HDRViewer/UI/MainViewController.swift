import AppKit

final class MainViewController: NSViewController {
    private let browserViewController = BrowserViewController()
    private let metadataPanel = MetadataPanelViewController()
    private let imageViewController = ImageViewController()
    private let filmstripViewController = FilmstripViewController()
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
    private lazy var sidebarContainer = SidebarContainerViewController(
        treeViewController: browserViewController,
        metadataPanel: metadataPanel
    )
    private lazy var contentContainer = ContentContainerViewController(
        imageViewController: imageViewController,
        filmstripViewController: filmstripViewController
    )

    private let openButton = NSButton(title: "打开文件夹", target: nil, action: nil)
    private let recentButton = NSPopUpButton(frame: .zero, pullsDown: true)
    private let refreshButton = NSButton(title: "刷新", target: nil, action: nil)
    private let pathLabel = NSTextField(labelWithString: "未选择文件夹")
    private let statusLabel = NSTextField(labelWithString: "")

    private var scanTask: ScanTask?
    private var scanGeneration: UInt64 = 0
    private var isScanning = false
    private var pendingRescan = false
    private var lastSkippedCount = 0
    private var statusResetWorkItem: DispatchWorkItem?
    private var rootURL: URL?
    private(set) var showsDebugInfo = UserDefaults.standard.bool(forKey: "HDRViewer.showDebugInfo")

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        buildUI()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        // 侧栏折叠后分隔线几乎不可见，用户容易陷入「左栏消失且打不开」；
        // 启动时强制展开，需要隐藏时用「查看 → 隐藏目录栏」。
        if sidebarSplitItem?.isCollapsed == true {
            sidebarSplitItem?.isCollapsed = false
        }
        updateSidebarEdgeHandle()
        browserViewController.focus()
    }

    private func buildUI() {
        let topBar = NSVisualEffectView()
        topBar.material = .headerView
        topBar.blendingMode = .withinWindow
        topBar.state = .active
        topBar.translatesAutoresizingMaskIntoConstraints = false

        openButton.target = self
        openButton.action = #selector(openFolder(_:))
        openButton.bezelStyle = .rounded

        refreshButton.target = self
        refreshButton.action = #selector(refreshClicked(_:))
        refreshButton.bezelStyle = .rounded
        refreshButton.isEnabled = false

        recentButton.bezelStyle = .rounded
        recentButton.controlSize = .regular
        recentButton.setContentHuggingPriority(.required, for: .horizontal)
        recentButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 96).isActive = true
        rebuildRecentMenu()

        pathLabel.textColor = .secondaryLabelColor
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        statusLabel.textColor = .secondaryLabelColor
        statusLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        statusLabel.setContentHuggingPriority(.required, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [openButton, recentButton, refreshButton, pathLabel, spacer, statusLabel])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(stack)
        view.addSubview(topBar)

        // 左栏：上半目录树、下半元数据；右栏：上半预览、下半胶片条。
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarContainer)
        sidebarItem.minimumThickness = 240
        sidebarItem.maximumThickness = 520
        sidebarItem.canCollapse = true

        let contentItem = NSSplitViewItem(viewController: contentContainer)
        contentItem.minimumThickness = 320

        let splitViewController = MainSplitViewController()
        splitViewController.splitView.isVertical = true
        splitViewController.splitView.dividerStyle = .thin
        splitViewController.splitView.autosaveName = "HDRViewer.MainSplit"
        splitViewController.addSplitViewItem(sidebarItem)
        splitViewController.addSplitViewItem(contentItem)
        sidebarSplitItem = sidebarItem
        self.splitViewController = splitViewController

        addChild(splitViewController)
        let splitView = splitViewController.view
        splitView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(splitView)
        // 折叠后左缘的可拖动命中带，必须叠在 split view 之上才能收到事件。
        view.addSubview(sidebarEdgeHandle)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 46),

            stack.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -12),
            stack.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            splitView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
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
            self?.showImage(item)
            // 点击缩略图后 AppKit 会把焦点给 NSCollectionView；延后一帧交回目录树，
            // 让 ←/→ 继续按树的规则切图。
            DispatchQueue.main.async { [weak self] in
                self?.browserViewController.focus()
            }
        }
        browserViewController.onNavigateImage = { [weak self] offset in
            guard let self, self.browserViewController.selectedFolderHasImages else { return false }
            self.filmstripViewController.selectRelative(offset: offset)
            return true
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
        imageViewController.setDebugInfoVisible(showsDebugInfo)
        imageViewController.setZoomMode(ViewPreferences.zoomMode)
        imageViewController.applyBackground(ViewPreferences.background)
        imageViewController.clear()
        contentContainer.setFilmstripAvailable(false)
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
        panel.prompt = "打开"
        panel.message = "选择一个包含图像的文件夹"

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
            rebuildRecentMenu()
            return
        }

        rootURL = url
        pathLabel.stringValue = url.path
        view.window?.title = "HDR Viewer — \(url.lastPathComponent)"
        refreshButton.isEnabled = true
        recentFolders.add(url)
        rebuildRecentMenu()
        filmstripViewController.removeAllThumbnails()
        folderWatcher.start(url: url)
        startScan(preserveSelection: false)
    }

    @objc private func openRecent(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        openFolder(at: url)
    }

    private func rebuildRecentMenu() {
        if recentButton.menu == nil {
            recentButton.menu = NSMenu()
        }
        recentButton.removeAllItems()
        recentButton.addItem(withTitle: "最近")

        let urls = recentFolders.urls
        guard !urls.isEmpty else {
            let empty = NSMenuItem(title: "暂无最近文件夹", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            recentButton.menu?.addItem(empty)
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
            recentButton.menu?.addItem(item)
        }
    }

    @objc private func refreshClicked(_ sender: Any?) {
        refresh()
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
        var start = sidebarContainer.view.frame.width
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
            let width = sidebarContainer.view.frame.width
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
            "[HDRViewer] sidebar edge delta=\(delta) collapsed=\(isSidebarCollapsed) width=\(sidebarContainer.view.frame.width)"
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

    func setZoomMode(_ mode: ViewPreferences.ZoomMode) {
        ViewPreferences.zoomMode = mode
        imageViewController.setZoomMode(mode)
    }

    func setBackground(_ style: ViewPreferences.Background) {
        ViewPreferences.background = style
        imageViewController.applyBackground(style)
    }

    func setThumbnailSize(_ size: ViewPreferences.ThumbnailSize) {
        ViewPreferences.thumbnailSize = size
        filmstripViewController.applyThumbnailSizePreference()
    }

    func toggleDebugInfo() {
        showsDebugInfo.toggle()
        UserDefaults.standard.set(showsDebugInfo, forKey: "HDRViewer.showDebugInfo")
        imageViewController.setDebugInfoVisible(showsDebugInfo)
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
            ? "自动（\(MemoryCachePreferences.formatted(effective))）"
            : MemoryCachePreferences.formatted(effective)
        showTransientStatus("内存缓存上限 \(text)")
    }

    /// 菜单入口：大图解码尺寸（0 表示全尺寸）。
    func setDecodeDimension(_ value: Int) {
        DecodePreferences.setMaxDecodeDimension(value)
        // 尺寸变了，旧缓存里的图不能再用；清掉后按新设置重新解码当前图。
        loader.applyMemoryBudget()

        let text = value > 0 ? "长边 ≤ \(value)" : "全尺寸"
        showTransientStatus("大图解码 \(text)")

        if let item = currentImage {
            loadImage(item)
        }
    }

    /// 菜单入口：清理缩略图磁盘缓存。
    func clearThumbnailCache() {
        guard let window = view.window else { return }

        filmstripViewController.thumbnailCacheSize { [weak self] bytes in
            guard let self else { return }
            let sizeText = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)

            let alert = NSAlert()
            alert.messageText = "清理缩略图缓存？"
            alert.informativeText = "当前占用 \(sizeText)。清理后胶片条缩略图会重新生成，原图不受影响。"
            alert.addButton(withTitle: "清理")
            alert.addButton(withTitle: "取消")

            alert.beginSheetModal(for: window) { [weak self] response in
                guard response == .alertFirstButtonReturn, let self else { return }

                self.filmstripViewController.clearThumbnailDiskCache { released in
                    let freedText = ByteCountFormatter.string(fromByteCount: released, countStyle: .file)
                    self.showTransientStatus("已清理缩略图缓存 \(freedText)")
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
    /// 调试用：拖动左栏/右栏分隔线（delta 向上为正）。
    func debugDragDivider(left delta: CGFloat) {
        sidebarContainer.debugDragMetadata(by: delta)
    }

    /// 调试用：在左栏分隔线上注入真实鼠标拖动事件。
    func debugRealDragLeft(by delta: CGFloat) {
        sidebarContainer.debugRealDrag(by: delta)
    }
    func debugRealDragRight(by delta: CGFloat) {
        contentContainer.debugRealDrag(by: delta)
    }
    func debugToggleMetadataCollapse() {
        sidebarContainer.toggleMetadataCollapse()
    }
    #if DEBUG
    func debugSetZoom(_ raw: Int) { if let m = ViewPreferences.ZoomMode(rawValue: raw) { setZoomMode(m) } }
    func debugSetBackground(_ raw: Int) { if let b = ViewPreferences.Background(rawValue: raw) { setBackground(b) } }
    func debugSetThumb(_ raw: Int) { if let t = ViewPreferences.ThumbnailSize(rawValue: raw) { setThumbnailSize(t) } }
    #endif
    func debugDragDivider(right delta: CGFloat) {
        contentContainer.debugDragFilmstrip(by: delta)
    }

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

    var isMetadataHidden: Bool { sidebarContainer.isMetadataHidden }
    var isFilmstripHidden: Bool { contentContainer.isFilmstripHidden }

    func toggleMetadata() {
        if sidebarContainer.isMetadataHidden {
            sidebarContainer.revealMetadata()
        } else {
            sidebarContainer.setMetadataHidden(true)
        }
    }

    func toggleMetadataCollapse() {
        sidebarContainer.toggleMetadataCollapse()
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
        loadWorkItem?.cancel()
        loadingWorkItem?.cancel()
        loader.cancelPrefetch()
        scanGeneration &+= 1
        let generation = scanGeneration
        if !preserveSelection {
            browserViewController.clear()
            filmstripViewController.clear()
            contentContainer.setFilmstripAvailable(false)
            currentFolderURL = nil
            currentFolderItems = []
            currentImage = nil
            imageViewController.clear()
            metadataPanel.clear()
        }
        browserViewController.beginScanning()
        statusLabel.stringValue = "扫描中…"
        NSLog("[HDRViewer] scan \(rootURL.path)")

        isScanning = true
        scanTask = scanner.scan(root: rootURL) { [weak self] result in
            guard let self, self.scanGeneration == generation else { return }

            self.isScanning = false
            self.lastSkippedCount = result.skippedCount
            NSLog("[HDRViewer] scan done items=\(result.items.count) skipped=\(result.skippedCount)")
            self.browserViewController.setItems(result.items, root: rootURL)
            self.updateStatus(count: result.items.count)

            // setItems 会重建目录树并回调 folderDidChange，
            // 由它恢复「上次那张」或首张；同一张图不会重复解码。

            if self.pendingRescan {
                self.pendingRescan = false
                self.startScan()
            }
        }

        browserViewController.focus()
    }

    private func updateStatus(count: Int) {
        let suffix = lastSkippedCount > 0 ? "，跳过 \(lastSkippedCount) 项" : ""
        statusLabel.stringValue = "\(count) 张\(suffix)"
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
            ? "本目录没有直接图片，\(descendantCount) 张在子目录"
            : "这个目录没有图片"

        contentContainer.setFilmstripAvailable(!images.isEmpty)

        contentContainer.setFilmstripAvailable(!images.isEmpty)

        let preferred = folderMemory.preferredImage(in: url, from: images)
        filmstripViewController.configure(
            folderName: name,
            images: images,
            selected: preferred,
            emptyHint: emptyHint
        )

        guard let preferred else {
            loadWorkItem?.cancel()
            loadingWorkItem?.cancel()
            loader.cancelPrefetch()
            currentImage = nil
            imageViewController.clear()
            metadataPanel.clear()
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
                return
            }
            if let fileID = item.fileID, fileID == current.fileID,
               item.modificationDate == current.modificationDate {
                // 只是改名/移动，画面不变
                currentImage = item
                remember(item)
                filmstripViewController.select(item: item, notify: false)
                imageViewController.updateFileName(item.displayPath)
                metadataPanel.updateFileName(item.displayPath)
                return
            }
        }

        currentImage = item
        remember(item)
        filmstripViewController.select(item: item, notify: false)
        loadImage(item)
    }

    private func remember(_ item: ImageItem) {
        guard let folder = currentFolderURL else { return }
        folderMemory.remember(item, in: folder, images: currentFolderItems)
    }

    private func loadImage(_ item: ImageItem) {
        loadWorkItem?.cancel()
        loadingWorkItem?.cancel()
        updatePrefetchDirection(for: item)

        // 内存/预取已就绪时直接出图，不显示「正在解码」。
        if let loaded = loader.takeImmediate(item: item) {
            previewToken &+= 1
            imageViewController.display(loaded, fileName: item.displayPath)
            metadataPanel.update(fileName: item.displayPath, metadata: loaded.metadata)
            prefetchAround(item)
            return
        }

        // 小图通常 0.2 秒内解完；延迟显示加载态，避免每次切换都闪一下。
        let loadingItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.imageViewController.showLoading(fileName: item.displayPath)
            self.requestPreview(for: item)
        }
        loadingWorkItem = loadingItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: loadingItem)

        // 连按方向键时只解码最后选中的那张，避免多张大图并发解码。
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NSLog("[HDRViewer] decode \(item.url.path)")

            self.loader.load(item: item) { [weak self] result in
                guard let self else { return }
                self.loadingWorkItem?.cancel()
                // 全图结果到达后作废还在路上的预览回调。
                self.previewToken &+= 1

                switch result {
                case .success(let loaded):
                    self.imageViewController.display(loaded, fileName: item.displayPath)
                    self.metadataPanel.update(fileName: item.displayPath, metadata: loaded.metadata)
                case .failure(let error):
                    if case ImageLoadError.cancelled = error { return }
                    self.metadataPanel.clear()
                    self.imageViewController.showMessage("无法解码 \(item.displayPath)：\(error.localizedDescription)")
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
