import AppKit

/// 侧边栏浏览器：按目录层级展示文件夹与图片，文件夹可展开/折叠。
///
/// 递归扫描时不再把所有图片摊成一个长列表——文件夹是一个可折叠节点，
/// 右侧显示该目录（含子目录）里的图片数量。
final class BrowserViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
    var onSelect: ((ImageItem) -> Void)?
    var onTogglePlayback: (() -> Void)?
    var onPreviousFrame: (() -> Void)?
    var onNextFrame: (() -> Void)?

    /// 树深度优先顺序下的全部图片，供「上一张/下一张」使用。
    private(set) var items: [ImageItem] = []

    let outlineView = ImageOutlineView()

    private let backgroundView = NSVisualEffectView()
    private let headerTitleLabel = NSTextField(labelWithString: "")
    private let headerCountLabel = NSTextField(labelWithString: "")
    private let scrollView = NSScrollView()
    private let thumbnailProvider = ThumbnailProvider()
    private var suppressSelectionCallback = false

    private let emptyTitleLabel = NSTextField(labelWithString: "打开一个文件夹开始")
    private let emptySubtitleLabel = NSTextField(labelWithString: "支持 HEIC、AVIF、JXL、RAW、Ultra HDR 等格式")
    private lazy var emptyStateStack = NSStackView(views: [emptyTitleLabel, emptySubtitleLabel])

    private var rootNode: BrowserNode?
    private var rootURL: URL?
    private var scope: FolderScope = .currentFolder
    private var expandedPaths: Set<String> = []
    private var nodeByURL: [URL: BrowserNode] = [:]
    private var nodeByPath: [String: BrowserNode] = [:]
    /// 选中文件夹时不清空预览，记住最后查看的图片。
    private var lastSelectedImage: ImageItem?
    /// 当前选中的文件夹路径；重建树后用它还原文件夹选中（图片选中时为 nil）。
    private var selectedFolderPath: String?

    override func loadView() {
        view = NSView()

        backgroundView.material = .sidebar
        backgroundView.blendingMode = .behindWindow
        backgroundView.state = .followsWindowActiveState
        backgroundView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(backgroundView)

        headerTitleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        headerTitleLabel.lineBreakMode = .byTruncatingMiddle
        headerTitleLabel.translatesAutoresizingMaskIntoConstraints = false

        headerCountLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        headerCountLabel.textColor = .secondaryLabelColor
        headerCountLabel.alignment = .right
        headerCountLabel.setContentHuggingPriority(.required, for: .horizontal)
        headerCountLabel.translatesAutoresizingMaskIntoConstraints = false

        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(headerTitleLabel)
        header.addSubview(headerCountLabel)
        view.addSubview(header)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("node"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.style = .sourceList
        outlineView.selectionHighlightStyle = .sourceList
        outlineView.rowHeight = 44
        outlineView.indentationPerLevel = 12
        outlineView.usesAlternatingRowBackgroundColors = false
        outlineView.allowsMultipleSelection = false
        outlineView.allowsEmptySelection = true
        outlineView.backgroundColor = .clear
        outlineView.floatsGroupRows = false
        outlineView.autoresizesOutlineColumn = true
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.onPreviousImage = { [weak self] in
            self?.selectRelative(offset: -1)
        }
        outlineView.onNextImage = { [weak self] in
            self?.selectRelative(offset: 1)
        }
        outlineView.onTogglePlayback = { [weak self] in
            self?.onTogglePlayback?()
        }
        outlineView.onPreviousFrame = { [weak self] in
            self?.onPreviousFrame?()
        }
        outlineView.onNextFrame = { [weak self] in
            self?.onNextFrame?()
        }

        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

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
            backgroundView.topAnchor.constraint(equalTo: view.topAnchor),
            backgroundView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backgroundView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            backgroundView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            header.topAnchor.constraint(equalTo: view.topAnchor),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 38),

            headerTitleLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 14),
            headerTitleLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            headerTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: headerCountLabel.leadingAnchor, constant: -6),

            headerCountLabel.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -12),
            headerCountLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),

            scrollView.topAnchor.constraint(equalTo: header.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            emptyStateStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyStateStack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            emptyStateStack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 20),
            emptyStateStack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -20)
        ])

        showEmptyState(title: "打开一个文件夹开始", subtitle: "支持 HEIC、AVIF、JXL、RAW、Ultra HDR 等格式")
    }

    // MARK: - 数据入口

    func setItems(_ items: [ImageItem], root: URL, scope: FolderScope) {
        if root != rootURL || scope != self.scope {
            // 换了根目录或范围，旧的文件夹路径不再有意义
            selectedFolderPath = nil
        }
        self.rootURL = root
        self.scope = scope
        self.items = items
        headerTitleLabel.stringValue = root.lastPathComponent.isEmpty ? root.path : root.lastPathComponent
        headerCountLabel.stringValue = "\(items.count) 张"

        if items.isEmpty {
            showEmptyState(title: "没有找到可显示的图像", subtitle: "换一个文件夹，或检查格式是否受支持")
        } else {
            hideEmptyState()
        }

        rebuildTree(preservingSelection: true)
    }

    /// 增量更新：结构没变时只刷新变化的行，变了才重建树（并保留展开与选中）。
    func applyDiff(_ newItems: [ImageItem], changedURLs: Set<URL>, root: URL, scope: FolderScope) {
        let structureChanged = newItems.map(\.url) != items.map(\.url) || root != rootURL || scope != self.scope
        if structureChanged {
            setItems(newItems, root: root, scope: scope)
            return
        }

        items = newItems
        for url in changedURLs {
            guard let node = nodeByURL[url], outlineView.row(forItem: node) >= 0 else { continue }
            outlineView.reloadItem(node)
        }
    }

    func beginScanning() {
        if items.isEmpty {
            showEmptyState(title: "正在扫描…", subtitle: "请稍候")
        }
    }

    func clear() {
        items = []
        rootNode = nil
        rootURL = nil
        nodeByURL.removeAll()
        nodeByPath.removeAll()
        expandedPaths.removeAll()
        lastSelectedImage = nil
        selectedFolderPath = nil
        headerTitleLabel.stringValue = ""
        headerCountLabel.stringValue = ""
        outlineView.deselectAll(nil)
        outlineView.reloadData()
        showEmptyState(title: "打开一个文件夹开始", subtitle: "支持 HEIC、AVIF、JXL、RAW、Ultra HDR 等格式")
    }

    // MARK: - 选中

    var selectedItem: ImageItem? { lastSelectedImage }

    func select(item: ImageItem, notify: Bool = true) {
        guard let node = nodeByURL[item.url] ?? nodeByFileID(item.fileID) else { return }
        select(node: node, notify: notify)
    }

    /// 在当前可见的图片序列里前后移动。
    func selectRelative(offset: Int) {
        guard !items.isEmpty else { return }
        let currentIndex = lastSelectedImage.flatMap { image in
            items.firstIndex { $0.url == image.url }
        }
        let target: Int
        if let currentIndex {
            target = min(max(currentIndex + offset, 0), items.count - 1)
        } else {
            target = offset >= 0 ? 0 : items.count - 1
        }
        select(item: items[target])
    }

    func focus() {
        view.window?.makeFirstResponder(outlineView)
    }

    func clearThumbnailCache() {
        thumbnailProvider.removeAll()
    }

    func thumbnailCacheSize(completion: @escaping (Int64) -> Void) {
        thumbnailProvider.diskCacheSize(completion: completion)
    }

    func clearThumbnailDiskCache(completion: @escaping (Int64) -> Void) {
        thumbnailProvider.clearDiskCache { [weak self] released in
            self?.outlineView.reloadData()
            completion(released)
        }
    }

    // MARK: - 树构建

    private func rebuildTree(preservingSelection: Bool) {
        guard let root = rootURL else {
            rootNode = nil
            outlineView.reloadData()
            return
        }

        captureExpansionState()
        let previousSelection = preservingSelection ? (lastSelectedImage ?? selectedItem) : nil
        let previousFolderPath = preservingSelection ? selectedFolderPath : nil
        let savedExpanded = expandedPaths
        let scrollOrigin = scrollView.contentView.bounds.origin

        let node = BrowserTreeBuilder.build(items: items, root: root, scope: scope)
        rootNode = node
        indexNodes(node)

        // items 以树顺序为准，保证「上一张/下一张」与视觉顺序一致
        var imageNodes: [BrowserNode] = []
        node.collectImages(into: &imageNodes)
        items = imageNodes.compactMap(\.imageItem)
        headerCountLabel.stringValue = "\(items.count) 张"

        suppressSelectionCallback = true
        outlineView.reloadData()

        // 还原展开状态；首次加载保持全折叠，让目录结构先呈现出来
        if !savedExpanded.isEmpty {
            for path in savedExpanded.sorted(by: { $0.count < $1.count }) {
                if let target = nodeByPath[path] {
                    outlineView.expandItem(target)
                }
            }
        }
        suppressSelectionCallback = false

        if let previousFolderPath, let folderNode = nodeByPath[previousFolderPath] {
            select(node: folderNode, notify: false)
        } else if let previousSelection {
            select(item: previousSelection, notify: false)
        } else if let first = items.first {
            select(item: first, notify: false)
        }

        scrollView.contentView.scroll(to: scrollOrigin)
        scrollView.reflectScrolledClipView(scrollView.contentView)

    }

    /// 记录当前真实的展开状态（用户可能在两次重建之间展开/折叠过）。
    private func captureExpansionState() {
        guard let rootNode else {
            expandedPaths.removeAll()
            return
        }
        var expanded = Set<String>()
        func walk(_ node: BrowserNode) {
            if node.isFolder, node !== rootNode, outlineView.isItemExpanded(node) {
                expanded.insert(node.relativePath)
            }
            for child in node.children where child.isFolder {
                walk(child)
            }
        }
        walk(rootNode)
        expandedPaths = expanded
    }
    private func indexNodes(_ node: BrowserNode) {
        if node.isFolder {
            nodeByPath[node.relativePath] = node
        } else if let item = node.imageItem {
            nodeByURL[item.url] = node
        }
        for child in node.children {
            indexNodes(child)
        }
    }

    private func nodeByFileID(_ fileID: Data?) -> BrowserNode? {
        guard let fileID else { return nil }
        return nodeByURL.values.first { $0.imageItem?.fileID == fileID }
    }

    private func select(node: BrowserNode, notify: Bool) {
        reveal(node)
        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return }

        suppressSelectionCallback = !notify
        outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        outlineView.scrollRowToVisible(row)
        suppressSelectionCallback = false
        if let item = node.imageItem {
            lastSelectedImage = item
            selectedFolderPath = nil
        } else {
            // 文件夹选中时预览的图片保持不变，不覆盖 lastSelectedImage
            selectedFolderPath = node.relativePath
        }
    }

    /// 展开祖先目录，让节点可见（根节点本身不在列表里，跳过）。
    private func reveal(_ node: BrowserNode) {
        for ancestor in node.ancestorsIncludingSelf where ancestor.isFolder {
            guard ancestor !== rootNode else { continue }
            if !outlineView.isItemExpanded(ancestor) {
                outlineView.expandItem(ancestor)
            }
        }
    }

    // MARK: - NSOutlineViewDataSource

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if let node = item as? BrowserNode {
            return node.children.count
        }
        return rootNode?.children.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let node = item as? BrowserNode {
            return node.children[index]
        }
        guard let rootNode else { return BrowserNode(kind: .folder(URL(fileURLWithPath: "/")), title: "") }
        return rootNode.children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? BrowserNode)?.isFolder ?? false
    }

    // MARK: - NSOutlineViewDelegate

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        (item as? BrowserNode)?.isFolder == true ? 32 : 44
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? BrowserNode else { return nil }

        if node.isFolder {
            let cell = (outlineView.makeView(withIdentifier: FolderCellView.identifier, owner: self) as? FolderCellView)
                ?? FolderCellView(frame: .zero)
            cell.configure(with: node)
            return cell
        }

        guard let imageItem = node.imageItem else { return nil }
        let cell = (outlineView.makeView(withIdentifier: ImageCellView.identifier, owner: self) as? ImageCellView)
            ?? ImageCellView(frame: .zero)
        cell.configure(with: imageItem)

        thumbnailProvider.thumbnail(for: imageItem, maxPixelSize: 96) { [weak cell] image in
            guard let cell else { return }
            cell.setThumbnail(image, for: imageItem.url)
        }
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !suppressSelectionCallback else { return }
        guard let node = outlineView.item(atRow: outlineView.selectedRow) as? BrowserNode else { return }

        guard let item = node.imageItem else {
            // 选中文件夹：直接跳到它内部的第一张图（本目录优先，没有才进子目录）。
            // 选中行仍停在文件夹上，方便继续用 ←/→ 折叠展开。
            selectedFolderPath = node.relativePath
            if let first = node.firstImageNode?.imageItem {
                lastSelectedImage = first
                onSelect?(first)
            }
            return
        }
        selectedFolderPath = nil
        lastSelectedImage = item
        onSelect?(item)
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
