import AppKit

/// 侧边栏：只展示目录树，选中目录后由胶片条显示该目录的直接图片。
///
/// 根目录也是一个可见的节点，这样根目录里的图片同样可以浏览；
/// 目录徽标显示「本目录直接包含的图片数」，与胶片条一致。
final class BrowserViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
    /// 选中目录时回调：目录 URL、该目录的直接图片（按文件名排序）、含子目录的图片总数。
    var onSelectFolder: ((URL, [ImageItem], Int) -> Void)?
    var onTogglePlayback: (() -> Void)?
    var onPreviousFrame: (() -> Void)?
    var onNextFrame: (() -> Void)?
    /// 当前目录有图片时，←/→ 切图；返回是否处理了该按键。
    var onNavigateImage: ((Int) -> Bool)?
    /// 目录树里的 Return：在单张与网格模式之间切换。
    var onToggleViewMode: (() -> Void)?

    let outlineView = ImageOutlineView()

    private let headerTitleLabel = NSTextField(labelWithString: L10n.t("目录", "Folders"))
    private let pathLabel = NSTextField(labelWithString: "")
    private let footerLine = HairlineView(frame: .zero)
    private let glassView = GlassSurfaceView(
        cornerRadius: 0,
        tint: Theme.panelGlassTint,
        fallbackMaterial: .sidebar
    )
    private let scrollView = NSScrollView()
    private let searchField = NSSearchField()
    private var searchWorkItem: DispatchWorkItem?
    private var suppressSelectionCallback = false
    private var windowKeyObservers: [NSObjectProtocol] = []

    private let emptyTitleLabel = NSTextField(labelWithString: L10n.t("打开一个文件夹开始", "Open a folder to begin"))
    private let emptySubtitleLabel = NSTextField(labelWithString: L10n.t(
        "支持 HEIC、AVIF、JXL、RAW、Ultra HDR 等格式",
        "Supports HEIC, AVIF, JXL, RAW, Ultra HDR, and more"
    ))
    private lazy var emptyStateStack = NSStackView(views: [emptyTitleLabel, emptySubtitleLabel])

    private var folderTree: FolderTree?
    private var rootNode: BrowserNode?
    private var rootURL: URL?
    private(set) var allItems: [ImageItem] = []
    private var expandedPaths: [String] = []
    /// 相对路径 → 节点，用于展开/选中恢复。
    private var nodeByPath: [String: BrowserNode] = [:]
    /// 标准化后的目录路径 → 节点；菜单校验等热路径按 URL 查找走这里。
    private var nodeByStandardizedPath: [String: BrowserNode] = [:]
    /// 符号链接规范化结果缓存，仅在标准化路径查不到时按需填充。
    private var canonicalPathCache: [String: String] = [:]
    private var selectedFolderPath: String?
    /// 目录树唯一的列；宽度在 `viewDidLayout` 里跟随可视宽度。
    private var nodeColumn: NSTableColumn?
    /// 数量文本的叠加层，按可见行复用。
    private var countOverlayLabels: [NSTextField] = []
    /// 叠加层标签上次显示的文本与宽度，避免滚动时重复排版。
    private var countOverlayText: [String] = []
    private var countOverlayWidth: [CGFloat] = []

    override func viewDidLayout() {
        super.viewDidLayout()
        let visibleWidth = scrollView.contentView.bounds.width
        guard visibleWidth > 0 else { return }
        syncColumnWidth()
        if abs(outlineView.frame.width - visibleWidth) > 0.5 {
            outlineView.frame = NSRect(
                x: 0,
                y: 0,
                width: visibleWidth,
                height: max(outlineView.frame.height, scrollView.contentView.bounds.height)
            )
        }
        refreshCountOverlay()
    }

    @objc private func handleScrollerScroll(_ notification: Notification) {
        refreshCountOverlay()
    }

    deinit {
        windowKeyObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    override func loadView() {
        view = NSView()
        view.wantsLayer = true

        // 全高玻璃：采样窗口底层的模糊图像，侧栏本身不遮挡画面。
        view.addSubview(glassView)

        headerTitleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        headerTitleLabel.textColor = .secondaryLabelColor
        headerTitleLabel.lineBreakMode = .byTruncatingMiddle
        headerTitleLabel.translatesAutoresizingMaskIntoConstraints = false

        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(headerTitleLabel)
        view.addSubview(header)

        searchField.placeholderString = L10n.t("搜索目录", "Search folders")
        searchField.setAccessibilityLabel(L10n.t("搜索目录", "Search folders"))
        searchField.controlSize = .small
        searchField.font = .systemFont(ofSize: 11)
        searchField.isEnabled = false
        searchField.target = self
        searchField.action = #selector(submitSearch(_:))
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(searchField)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("node"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.style = .sourceList
        outlineView.selectionHighlightStyle = .none
        outlineView.rowHeight = 30
        outlineView.indentationPerLevel = 14
        outlineView.usesAlternatingRowBackgroundColors = false
        outlineView.allowsMultipleSelection = false
        outlineView.allowsEmptySelection = true
        outlineView.backgroundColor = .clear
        outlineView.floatsGroupRows = false
        // 关闭按内容自动算列宽：展开子目录后列宽会滞后于新行，
        // 导致数量文本被排到可视区外。列宽统一由 viewDidLayout 设为可视宽度。
        outlineView.autoresizesOutlineColumn = false
        nodeColumn = column
        column.width = 200
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.onTogglePlayback = { [weak self] in
            self?.onTogglePlayback?()
        }
        outlineView.onPreviousFrame = { [weak self] in
            self?.onPreviousFrame?()
        }
        outlineView.onNextFrame = { [weak self] in
            self?.onNextFrame?()
        }
        outlineView.onNavigateImage = { [weak self] offset in
            self?.onNavigateImage?(offset) ?? false
        }
        outlineView.onToggleViewMode = { [weak self] in
            self?.onToggleViewMode?()
        }

        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScrollerScroll(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        // 侧栏底部显示根目录路径，替代原来顶栏里那条长路径。
        pathLabel.font = .systemFont(ofSize: 10)
        pathLabel.textColor = .tertiaryLabelColor
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.translatesAutoresizingMaskIntoConstraints = false

        let footer = NSView()
        footer.translatesAutoresizingMaskIntoConstraints = false
        footerLine.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(footerLine)
        footer.addSubview(pathLabel)
        view.addSubview(footer)

        emptyTitleLabel.font = .systemFont(ofSize: 15, weight: .medium)
        emptyTitleLabel.alignment = .center
        emptyTitleLabel.textColor = .labelColor

        emptySubtitleLabel.font = .systemFont(ofSize: 12)
        emptySubtitleLabel.alignment = .center
        emptySubtitleLabel.textColor = .secondaryLabelColor
        emptySubtitleLabel.lineBreakMode = .byWordWrapping
        emptySubtitleLabel.maximumNumberOfLines = 0

        emptyStateStack.orientation = .vertical
        emptyStateStack.alignment = .centerX
        emptyStateStack.spacing = 6
        emptyStateStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(emptyStateStack)

        NSLayoutConstraint.activate([
            glassView.topAnchor.constraint(equalTo: view.topAnchor),
            glassView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            glassView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            glassView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 6),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 36),

            headerTitleLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 14),
            headerTitleLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            headerTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor, constant: -12),

            scrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 6),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: footer.topAnchor),

            searchField.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 2),
            searchField.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            searchField.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            searchField.heightAnchor.constraint(equalToConstant: 24),

            footer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 28),

            footerLine.topAnchor.constraint(equalTo: footer.topAnchor),
            footerLine.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
            footerLine.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
            footerLine.heightAnchor.constraint(equalToConstant: 1),

            pathLabel.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 14),
            pathLabel.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -10),
            pathLabel.centerYAnchor.constraint(equalTo: footer.centerYAnchor),

            emptyStateStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyStateStack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            emptyStateStack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 20),
            emptyStateStack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -20),
            // 空状态副标题很长，不限制会把它当成侧栏的 fitting width。
            emptyStateStack.widthAnchor.constraint(lessThanOrEqualToConstant: 240)
        ])

        // selectionHighlightStyle = .none 时 AppKit 不随窗口 key 变化重绘行，
        // 这里监听 key 通知异步失效可见行；行绘制自己读 window.isKeyWindow，
        // 不依赖 AppKit 的 emphasis 簿记。
        let notificationCenter = NotificationCenter.default
        for keyName in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            windowKeyObservers.append(notificationCenter.addObserver(
                forName: keyName, object: nil, queue: .main
            ) { [weak self] _ in
                self?.refreshRowHighlights()
            })
        }

        showEmptyState(
            title: L10n.t("打开一个文件夹开始", "Open a folder to begin"),
            subtitle: L10n.t("支持 HEIC、AVIF、JXL、RAW、Ultra HDR 等格式", "Supports HEIC, AVIF, JXL, RAW, Ultra HDR, and more")
        )
    }

    // MARK: - 数据入口

    func setItems(_ items: [ImageItem], root: URL) {
        if root != rootURL {
            // 换了根目录，旧的文件夹路径不再有意义
            selectedFolderPath = nil
        }
        self.rootURL = root
        self.allItems = items
        pathLabel.stringValue = root.path
        searchField.isEnabled = true

        if items.isEmpty {
            showEmptyState(
                title: L10n.t("没有找到可显示的图像", "No displayable images found"),
                subtitle: L10n.t("换一个文件夹，或检查格式是否受支持", "Try another folder or check the format support")
            )
        } else {
            hideEmptyState()
        }

        rebuildTree(preservingSelection: true)
    }

    /// 增量更新：目录结构变化或文件内容变化（mtime/大小）都要重建，
    /// 因为缩略图与查看器缓存都以文件身份为 key，不更新会继续显示旧内容。
    /// 返回是否真正应用了新的列表。
    @discardableResult
    func applyDiff(_ newItems: [ImageItem], changedURLs: Set<URL>, root: URL) -> Bool {
        let structureChanged = root != rootURL || hasDifferentStructure(newItems)
        guard structureChanged || !changedURLs.isEmpty else { return false }
        setItems(newItems, root: root)
        return true
    }

    /// 结构比较：数量 + 逐项 URL，一次线性扫描，不额外分配两个 URL 数组。
    private func hasDifferentStructure(_ items: [ImageItem]) -> Bool {
        guard items.count == allItems.count else { return true }
        for index in items.indices where items[index].url != allItems[index].url {
            return true
        }
        return false
    }

    func beginScanning() {
        if allItems.isEmpty {
            showEmptyState(title: L10n.t("正在扫描…", "Scanning…"), subtitle: L10n.t("请稍候", "Please wait"))
        }
    }

    func clear() {
        allItems = []
        folderTree = nil
        rootNode = nil
        rootURL = nil
        nodeByPath.removeAll()
        nodeByStandardizedPath.removeAll()
        canonicalPathCache.removeAll()
        expandedPaths.removeAll()
        selectedFolderPath = nil
        pathLabel.stringValue = ""
        searchField.isEnabled = false
        searchField.stringValue = ""
        searchWorkItem?.cancel()
        outlineView.deselectAll(nil)
        outlineView.reloadData()
        showEmptyState(
            title: L10n.t("打开一个文件夹开始", "Open a folder to begin"),
            subtitle: L10n.t("支持 HEIC、AVIF、JXL、RAW、Ultra HDR 等格式", "Supports HEIC, AVIF, JXL, RAW, Ultra HDR, and more")
        )
    }

    // MARK: - 选中

    @objc private func submitSearch(_ sender: Any?) {
        searchWorkItem?.cancel()
        selectSearchMatch(searchField.stringValue)
        // Enter 结束搜索后把焦点还给目录树，F 等目录快捷键立即可用。
        focus()
    }

    private func selectSearchMatch(_ raw: String) {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }

        let match = nodeByPath.values
            .filter { $0.title.localizedCaseInsensitiveContains(query) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            .first
        guard let match else { return }
        select(node: match, notify: true)
    }

    /// 当前选中目录是否有直接图片，决定 ←/→ 是切图还是折叠/展开。
    var selectedFolderHasImages: Bool {
        guard let url = selectedFolderURL else { return false }
        return !(folderTree?.directImages[url]?.isEmpty ?? true)
    }

    var selectedFolderURL: URL? {
        guard let selectedFolderPath, let node = nodeByPath[selectedFolderPath] else { return rootURL }
        return node.folderURL
    }

    /// 幻灯片「包含子文件夹」：按目录树深度优先收集该目录及其所有后代的直接图片。
    /// 每个目录内部保持 FolderTree 的文件名顺序。
    func imagesInSubtree(of folderURL: URL) -> [ImageItem] {
        guard let tree = folderTree, let node = node(matching: folderURL) else { return [] }

        var result: [ImageItem] = []
        func collect(_ node: BrowserNode) {
            result.append(contentsOf: tree.directImages[node.folderURL] ?? [])
            for child in node.children {
                collect(child)
            }
        }
        collect(node)
        return result
    }

    /// 该目录子树里是否有图片；菜单校验只需要布尔值，不构造整个列表。
    func hasImagesInSubtree(of folderURL: URL) -> Bool {
        (node(matching: folderURL)?.descendantCount ?? 0) > 0
    }

    func focus() {
        view.window?.makeFirstResponder(outlineView)
    }

    func focusSearch() {
        guard searchField.isEnabled else { return }
        view.window?.makeFirstResponder(searchField)
    }

    /// 窗口 key 状态变化后重绘可见行（失焦换中性灰、聚焦换回主题色）。
    ///
    /// 异步一拍执行：等窗口完成 key 切换再失效；行绘制直接读
    /// `window.isKeyWindow`，即使早于 AppKit 的 emphasis 更新也是对的。
    private func refreshRowHighlights() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.view.window != nil else { return }
            self.outlineView.enumerateAvailableRowViews { row, _ in
                row.needsDisplay = true
            }
        }
    }

    /// 选中指定目录（用于菜单或外部恢复）。
    func selectFolder(at url: URL) {
        guard let node = node(matching: url) else { return }
        select(node: node, notify: true)
    }

    /// 按 URL 找节点：标准化路径直接命中；外部传入带符号链接的路径时才走
    /// 规范化兜底，避免菜单/工具栏校验每次都遍历整棵树并逐个解析路径。
    private func node(matching url: URL) -> BrowserNode? {
        if let node = nodeByStandardizedPath[url.standardizedFileURL.path] {
            return node
        }
        guard let canonical = canonicalPath(for: url) else { return nil }
        return nodeByStandardizedPath.values.first { canonicalPath(for: $0.folderURL) == canonical }
    }

    private func canonicalPath(for url: URL) -> String? {
        if let cached = canonicalPathCache[url.path] { return cached }
        guard let canonical = (try? url.resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath
        else { return nil }
        canonicalPathCache[url.path] = canonical
        return canonical
    }

    #if DEBUG
    /// 调试用：在目录行中间模拟一次鼠标点击（走真实的 mouseDown → 焦点交接链路）。
    func debugClickFolder(titled title: String) {
        guard let node = nodeByPath.values.first(where: { $0.title == title }),
              let window = view.window
        else { return }
        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return }

        var rect = outlineView.rect(ofRow: row)
        // 点在行的中间偏右，避开展开三角
        rect.origin.x += rect.width * 0.55
        rect.origin.y += rect.height / 2
        rect.size = NSSize(width: 1, height: 1)

        let point = outlineView.convert(rect.origin, to: nil)
        guard let down = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: point,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ), let up = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: point,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime + 0.05,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 0
        ) else { return }

        // 走窗口的完整派发链路，和真实点击一致；先排好抬起事件，避免跟踪循环卡住
        NSApp.postEvent(up, atStart: true)
        window.sendEvent(down)
    }

    /// 调试用：按标题选中目录，便于脚本化检查胶片条。
    func debugSelectFolder(titled title: String) {
        guard let node = nodeByPath.values.first(where: { $0.title == title }) else { return }
        select(node: node, notify: true)
    }

    /// 调试用：走搜索框同一条定位链路。
    func debugSearch(_ query: String) {
        searchField.stringValue = query
        selectSearchMatch(query)
    }
    #endif

    // MARK: - 树构建

    private func rebuildTree(preservingSelection: Bool) {
        guard let root = rootURL else {
            rootNode = nil
            outlineView.reloadData()
            return
        }

        captureExpansionState()
        let previousFolderPath = preservingSelection ? selectedFolderPath : nil
        let savedExpanded = expandedPaths
        let scrollOrigin = scrollView.contentView.bounds.origin

        let tree = BrowserTreeBuilder.build(items: allItems, root: root)
        folderTree = tree
        rootNode = tree.rootNode
        nodeByStandardizedPath.removeAll(keepingCapacity: true)
        canonicalPathCache.removeAll(keepingCapacity: true)
        indexNodes(tree.rootNode)

        suppressSelectionCallback = true
        outlineView.reloadData()

        // 根目录始终展开，子目录沿用上次的展开状态；数组本身是父先子后的
        // 先序顺序，直接按序展开即可，不需要每次重建再排序。
        outlineView.expandItem(tree.rootNode)
        for path in savedExpanded {
            if let target = nodeByPath[path] {
                outlineView.expandItem(target)
            }
        }
        suppressSelectionCallback = false

        let target = previousFolderPath.flatMap { nodeByPath[$0] } ?? tree.rootNode
        select(node: target, notify: false)
        notifyFolderSelection(target)

        scrollView.contentView.scroll(to: scrollOrigin)
        scrollView.reflectScrolledClipView(scrollView.contentView)

    }

    /// 记录当前真实的展开状态（用户可能在两次重建之间展开/折叠过）。
    /// 用先序数组保存：父节点一定排在子节点之前，重建时按序展开即可。
    private func captureExpansionState() {
        guard let rootNode else {
            expandedPaths.removeAll()
            return
        }
        var expanded: [String] = []
        var seen = Set<String>()
        func walk(_ node: BrowserNode) {
            if node !== rootNode, !node.children.isEmpty, outlineView.isItemExpanded(node),
               seen.insert(node.relativePath).inserted {
                expanded.append(node.relativePath)
            }
            for child in node.children {
                walk(child)
            }
        }
        walk(rootNode)
        expandedPaths = expanded
    }

    private func indexNodes(_ node: BrowserNode) {
        nodeByPath[node.relativePath] = node
        nodeByStandardizedPath[node.folderURL.standardizedFileURL.path] = node
        for child in node.children {
            indexNodes(child)
        }
    }

    private func select(node: BrowserNode, notify: Bool) {
        reveal(node)
        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return }

        suppressSelectionCallback = !notify
        outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        outlineView.scrollRowToVisible(row)
        suppressSelectionCallback = false
        selectedFolderPath = node.relativePath
    }

    /// 展开祖先目录，让节点可见；节点自身保持原来的展开状态。
    private func reveal(_ node: BrowserNode) {
        for ancestor in node.ancestorsIncludingSelf.dropLast() where !ancestor.children.isEmpty {
            if !outlineView.isItemExpanded(ancestor) {
                outlineView.expandItem(ancestor)
            }
        }
    }

    private func notifyFolderSelection(_ node: BrowserNode) {
        let images = folderTree?.directImages[node.folderURL] ?? []
        onSelectFolder?(node.folderURL, images, node.descendantCount)
    }

    // MARK: - NSOutlineViewDataSource

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if let node = item as? BrowserNode {
            return node.children.count
        }
        return rootNode == nil ? 0 : 1
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let node = item as? BrowserNode {
            return node.children[index]
        }
        guard let rootNode else { return BrowserNode(folderURL: URL(fileURLWithPath: "/"), title: "") }
        return rootNode
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        !((item as? BrowserNode)?.children.isEmpty ?? true)
    }

    // MARK: - NSOutlineViewDelegate

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        SidebarRowView()
    }

    /// 侧栏永远是单选：shift-click / Cmd+A / 键盘范围选择都只保留一个。
    func outlineView(
        _ outlineView: NSOutlineView,
        selectionIndexesForProposedSelection proposedSelectionIndexes: IndexSet
    ) -> IndexSet {
        guard !proposedSelectionIndexes.isEmpty else { return proposedSelectionIndexes }

        if outlineView.clickedRow >= 0, proposedSelectionIndexes.contains(outlineView.clickedRow) {
            return IndexSet(integer: outlineView.clickedRow)
        }
        if proposedSelectionIndexes.count > 1, let current = outlineView.selectedRowIndexes.first {
            return IndexSet(integer: current)
        }
        return IndexSet(integer: proposedSelectionIndexes.first ?? 0)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? BrowserNode else { return nil }
        let cell = (outlineView.makeView(withIdentifier: FolderCellView.identifier, owner: self) as? FolderCellView)
            ?? FolderCellView(frame: .zero)
        cell.configure(with: node)
        return cell
    }

    /// 每条可见行右侧叠一个数量标签，固定在侧栏可视区右缘。
    ///
    /// 不把数字放进单元格：outline view 会按层级缩进并等量收窄单元格，
    /// 深层节点的数字会被挤出可视区。叠加层挂在轮廓视图上，但 x 坐标
    /// 按「可视宽度」而不是 outline 自身宽度算，保证永远贴侧栏右缘。
    private func refreshCountOverlay() {
        let visibleRect = scrollView.contentView.bounds
        let visibleWidth = visibleRect.width
        let rightInset = FolderCellView.defaultCountTrailingInset
        var used = 0

        // 只处理可视行：滚动时耗时与树的总行数无关。
        let rows = outlineView.numberOfRows > 0
            ? outlineView.rows(in: visibleRect)
            : NSRange(location: 0, length: 0)
        for row in rows.location..<(rows.location + rows.length) {
            guard row >= 0, row < outlineView.numberOfRows else { continue }
            let rowRect = outlineView.rect(ofRow: row)
            guard rowRect.intersects(visibleRect) else { continue }
            guard let node = outlineView.item(atRow: row) as? BrowserNode,
                  node.imageCount > 0
            else { continue }

            let label: NSTextField
            if used < countOverlayLabels.count {
                label = countOverlayLabels[used]
            } else {
                label = Self.makeCountOverlayLabel()
                outlineView.addSubview(label)
                countOverlayLabels.append(label)
                countOverlayText.append("")
                countOverlayWidth.append(0)
            }
            let text = "\(node.imageCount)"
            if countOverlayText[used] != text {
                label.stringValue = text
                label.sizeToFit()
                countOverlayText[used] = text
                countOverlayWidth[used] = max(label.frame.width, 4)
            }
            used += 1
            let width = countOverlayWidth[used - 1]
            // 行坐标是 outline 坐标系；可视区在 outline 里的水平范围就是
            // [contentView.bounds.minX, +visibleWidth]。
            let rightEdge = visibleRect.minX + visibleWidth
            label.frame = NSRect(
                x: rightEdge - rightInset - width,
                y: rowRect.midY - label.frame.height / 2,
                width: width,
                height: label.frame.height
            )
            label.isHidden = false
        }

        for index in used..<countOverlayLabels.count {
            countOverlayLabels[index].isHidden = true
        }
    }

    private static func makeCountOverlayLabel() -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        label.textColor = .tertiaryLabelColor
        label.alignment = .right
        label.isEditable = false
        label.isSelectable = false
        return label
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        resyncAfterExpandCollapse()
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        resyncAfterExpandCollapse()
    }

    /// 展开/折叠后补一次排版。
    ///
    /// 通知到达时新行还没进入布局，此时读到的行数和滚动条状态都是旧的；
    /// 延后一帧等 AppKit 完成本轮布局再同步列宽和边距。
    private func resyncAfterExpandCollapse() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.syncColumnWidth()
            self.refreshCountOverlay()
        }
    }

    /// 按当前可视宽度（必要时扣除 legacy 滚动条）设置列宽。
    ///
    /// outline view 会把单元格右移 `indentationPerLevel * level` 并等量收窄，
    /// 所以列宽要额外加上最大缩进，保证最深的行右边缘仍落在可视区内。
    private func syncColumnWidth() {
        let visibleWidth = scrollView.contentView.bounds.width
        guard visibleWidth > 0 else { return }
        let scrollerWidth: CGFloat = scrollView.scrollerStyle == .legacy && needsVerticalScroller
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
            : 0
        // 建树时已记录最大层级，不必逐行读 level(forRow:)。
        let maxLevel = folderTree?.maxDepth ?? 0
        let compensation = CGFloat(maxLevel) * outlineView.indentationPerLevel
        let columnWidth = max(visibleWidth - scrollerWidth + compensation, 80)
        guard abs((nodeColumn?.width ?? 0) - columnWidth) > 0.5 else { return }
        nodeColumn?.width = columnWidth
        // 列宽变化后行视图不会自动重建，必须重载让单元格拿到新宽度。
        outlineView.reloadData()
        refreshCountOverlay()
    }

    /// 内容高度超过可视高度时才需要垂直滚动条。
    private var needsVerticalScroller: Bool {
        CGFloat(outlineView.numberOfRows) * outlineView.rowHeight
            > scrollView.contentView.bounds.height + 0.5
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        // selectionHighlightStyle = .none 时 AppKit 不保证失效选中行视图，
        // 显式重绘可见行，避免点击后高亮残留在旧行 / 不出现在新行。
        outlineView.enumerateAvailableRowViews { row, _ in
            row.needsDisplay = true
        }

        // 兜底：任何路径（包括程序化设置）留下多选时，收敛到最后一行。
        if outlineView.selectedRowIndexes.count > 1, let keep = outlineView.selectedRowIndexes.last {
            suppressSelectionCallback = true
            outlineView.selectRowIndexes(IndexSet(integer: keep), byExtendingSelection: false)
            suppressSelectionCallback = false
        }

        guard !suppressSelectionCallback else { return }
        guard let node = outlineView.item(atRow: outlineView.selectedRow) as? BrowserNode else { return }
        selectedFolderPath = node.relativePath
        notifyFolderSelection(node)
    }

    // MARK: - 空状态

    private func showEmptyState(title: String, subtitle: String) {
        emptyTitleLabel.stringValue = title
        emptySubtitleLabel.stringValue = subtitle
        emptyStateStack.isHidden = false
    }

    private func hideEmptyState() {
        emptyStateStack.isHidden = true
    }
}

extension BrowserViewController: NSSearchFieldDelegate {
    func controlTextDidChange(_ obj: Notification) {
        searchWorkItem?.cancel()
        let query = searchField.stringValue
        let work = DispatchWorkItem { [weak self] in
            self?.selectSearchMatch(query)
        }
        searchWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }
}

/// 侧边栏行：选中态自绘内嵌圆角，不依赖系统 accent。
///
/// emphasis 在绘制时直接读窗口 key 状态：`selectionHighlightStyle = .none` 下
/// AppKit 不传播 emphasis 变化，行视图自带的 `isEmphasized` 可能是任意旧值，
/// 不能作为绘制依据。窗口 key 变化由 `BrowserViewController` 监听通知后
/// 异步失效可见行，两者配合才没有残影。
private final class SidebarRowView: NSTableRowView {
    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        // 深色模式蓝底白字；浅色模式浅蓝底保留深色文字（Theme 的设计意图）。
        guard isSelected else { return .normal }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark ? .emphasized : .normal
    }

    override func drawBackground(in dirtyRect: NSRect) {
        // 行背景交给侧边栏底色；选中态画成内嵌圆角，失焦换成中性灰。
        guard isSelected else { return }
        let rect = bounds.insetBy(dx: 6, dy: 2)
        guard rect.width > 0 else { return }
        let emphasized = window?.isKeyWindow ?? false
        (emphasized ? Theme.selectionFill : Theme.selectionFillInactive).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        // 选中态已在 drawBackground 绘制。
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// 1pt 分隔线；外观切换时重新解析动态色。
private final class HairlineView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = Theme.hairline.cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
