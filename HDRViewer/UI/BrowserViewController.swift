import AppKit

final class BrowserViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    var onSelect: ((ImageItem) -> Void)?

    private(set) var items: [ImageItem] = []
    let tableView = ImageTableView()
    var onTogglePlayback: (() -> Void)?
    var onPreviousFrame: (() -> Void)?
    var onNextFrame: (() -> Void)?
    private let scrollView = NSScrollView()
    private let thumbnailProvider = ThumbnailProvider()
    private var suppressSelectionCallback = false

    private let emptyTitleLabel = NSTextField(labelWithString: "打开一个文件夹开始")
    private let emptySubtitleLabel = NSTextField(labelWithString: "支持 HEIC、AVIF、JXL、RAW、Ultra HDR 等格式")
    private lazy var emptyStateStack = NSStackView(views: [emptyTitleLabel, emptySubtitleLabel])

    override func loadView() {
        view = NSView()

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("image"))
        column.title = "图像"
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 48
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = false
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.delegate = self
        tableView.dataSource = self
        tableView.onPrevious = { [weak self] in
            self?.selectRelative(offset: -1)
        }
        tableView.onNext = { [weak self] in
            self?.selectRelative(offset: 1)
        }
        tableView.onTogglePlayback = { [weak self] in
            self?.onTogglePlayback?()
        }
        tableView.onPreviousFrame = { [weak self] in
            self?.onPreviousFrame?()
        }
        tableView.onNextFrame = { [weak self] in
            self?.onNextFrame?()
        }

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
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
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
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

    func setItems(_ items: [ImageItem]) {
        self.items = items
        // 列表刷新可能改变选中行，选中回调由调用方在还原后统一触发。
        suppressSelectionCallback = true
        tableView.reloadData()
        suppressSelectionCallback = false

        if items.isEmpty {
            showEmptyState(title: "没有找到可显示的图像", subtitle: "换一个文件夹，或检查格式是否受支持")
        } else {
            hideEmptyState()
        }
    }

    /// 增量应用 FSEvents 带来的变化：只增删受影响的行动，并尽量保留选中项。
    func applyDiff(_ newItems: [ImageItem], changedURLs: Set<URL>) {
        let oldItems = items
        guard !oldItems.isEmpty, !newItems.isEmpty else {
            setItems(newItems)
            return
        }

        let oldByURL = Dictionary(oldItems.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        let oldURLs = Set(oldByURL.keys)
        let newURLs = Set(newItems.map(\.url))

        let removedRows = IndexSet(oldItems.indices.filter { !newURLs.contains(oldItems[$0].url) })
        let insertedRows = IndexSet(newItems.indices.filter { !oldURLs.contains(newItems[$0].url) })

        var reloadRows = IndexSet()
        for (index, item) in newItems.enumerated() {
            guard let old = oldByURL[item.url] else { continue }
            if old != item || changedURLs.contains(item.url) {
                reloadRows.insert(index)
            }
        }

        let selectedURL = selectedItem?.url
        let selectedFileID = selectedItem?.fileID

        items = newItems
        suppressSelectionCallback = true
        tableView.beginUpdates()
        if !removedRows.isEmpty {
            tableView.removeRows(at: removedRows, withAnimation: [])
        }
        if !insertedRows.isEmpty {
            tableView.insertRows(at: insertedRows, withAnimation: [])
        }
        tableView.endUpdates()
        if !reloadRows.isEmpty {
            tableView.reloadData(forRowIndexes: reloadRows, columnIndexes: IndexSet(integer: 0))
        }
        suppressSelectionCallback = false

        if let selectedURL, let index = newItems.firstIndex(where: { $0.url == selectedURL }) {
            select(item: newItems[index], notify: false)
        } else if let selectedFileID, let index = newItems.firstIndex(where: { $0.fileID == selectedFileID }) {
            // 文件被改名或移动：内容没变，按 fileID 找回选中项，避免重新解码。
            select(item: newItems[index], notify: false)
        } else if let first = newItems.first {
            select(item: first)
        }
    }

    /// 重新扫描时保留列表内容，只在列表本来就为空时显示扫描占位。
    func beginScanning() {
        if items.isEmpty {
            showEmptyState(title: "正在扫描…", subtitle: "请稍候")
        }
    }

    func clearThumbnailCache() {
        thumbnailProvider.removeAll()
    }

    func thumbnailCacheSize(completion: @escaping (Int64) -> Void) {
        thumbnailProvider.diskCacheSize(completion: completion)
    }

    /// 清空缩略图缓存后重载列表，触发生成新缩略图。
    func clearThumbnailDiskCache(completion: @escaping (Int64) -> Void) {
        thumbnailProvider.clearDiskCache { [weak self] released in
            self?.tableView.reloadData()
            completion(released)
        }
    }

    func clear() {
        items = []
        tableView.deselectAll(nil)
        tableView.reloadData()
        showEmptyState(title: "打开一个文件夹开始", subtitle: "支持 HEIC、AVIF、JXL、RAW、Ultra HDR 等格式")
    }

    private func showEmptyState(title: String, subtitle: String) {
        emptyTitleLabel.stringValue = title
        emptySubtitleLabel.stringValue = subtitle
        emptyStateStack.isHidden = false
    }

    private func hideEmptyState() {
        emptyStateStack.isHidden = true
    }

    var selectedItem: ImageItem? {
        let row = tableView.selectedRow
        guard row >= 0, row < items.count else { return nil }
        return items[row]
    }

    func select(item: ImageItem, notify: Bool = true) {
        guard let index = items.firstIndex(of: item) else { return }
        suppressSelectionCallback = !notify
        tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        tableView.scrollRowToVisible(index)
        suppressSelectionCallback = false
    }

    func selectRelative(offset: Int) {
        guard !items.isEmpty else { return }

        let current = tableView.selectedRow
        let target: Int
        if current < 0 {
            target = offset >= 0 ? 0 : items.count - 1
        } else {
            target = min(max(current + offset, 0), items.count - 1)
        }

        tableView.selectRowIndexes(IndexSet(integer: target), byExtendingSelection: false)
        tableView.scrollRowToVisible(target)
        view.window?.makeFirstResponder(tableView)
    }

    func focus() {
        view.window?.makeFirstResponder(tableView)
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        items.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = items[row]
        let cell: ImageCellView

        if let reused = tableView.makeView(withIdentifier: ImageCellView.identifier, owner: self) as? ImageCellView {
            cell = reused
        } else {
            cell = ImageCellView(frame: .zero)
        }

        cell.configure(with: item)

        thumbnailProvider.thumbnail(for: item, maxPixelSize: 96) { [weak cell] image in
            guard let cell else { return }
            cell.setThumbnail(image, for: item.url)
        }

        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !suppressSelectionCallback else { return }
        let row = tableView.selectedRow
        guard row >= 0, row < items.count else { return }
        onSelect?(items[row])
    }
}
