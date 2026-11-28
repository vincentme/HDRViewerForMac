import AppKit

final class BrowserViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    var onSelect: ((ImageItem) -> Void)?

    private(set) var items: [ImageItem] = []
    let tableView = ImageTableView()
    private let scrollView = NSScrollView()
    private let thumbnailProvider = ThumbnailProvider()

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

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    func setItems(_ items: [ImageItem]) {
        self.items = items
        tableView.reloadData()
    }

    func clear() {
        items = []
        tableView.deselectAll(nil)
        tableView.reloadData()
    }

    func select(item: ImageItem) {
        guard let index = items.firstIndex(of: item) else { return }
        tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        tableView.scrollRowToVisible(index)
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
        let row = tableView.selectedRow
        guard row >= 0, row < items.count else { return }
        onSelect?(items[row])
    }
}
