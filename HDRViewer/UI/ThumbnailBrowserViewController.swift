import AppKit

final class ThumbnailContextImageView: NSImageView {
    var onContextMenu: ((NSEvent) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        onContextMenu?(event)
    }
}

/// 胶片条 / 网格共用的缩略图单元：异步取图、占位图、复用时的过期结果丢弃。
class ThumbnailBrowserItem: NSCollectionViewItem {
    let thumbnailView = ThumbnailContextImageView()
    var onContextMenu: ((NSEvent) -> NSMenu?)? {
        didSet { thumbnailView.onContextMenu = onContextMenu }
    }
    private var representedURL: URL?

    /// 子类覆盖：胶片条用 160，网格用 400。
    var thumbnailPixelSize: CGFloat { 160 }
    /// 胶片条加载前保持空白，网格显示占位图标。
    var showsPlaceholder: Bool { true }

    func configure(with item: ImageItem, provider: ThumbnailProvider) {
        representedURL = item.url
        setPlaceholderImage()
        provider.thumbnail(for: item, maxPixelSize: thumbnailPixelSize) { [weak self] image in
            guard let self, self.representedURL == item.url, let image else { return }
            self.thumbnailView.image = image
            self.thumbnailView.contentTintColor = nil
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        representedURL = nil
        view.toolTip = nil
        setPlaceholderImage()
    }

    private func setPlaceholderImage() {
        guard showsPlaceholder else {
            thumbnailView.image = nil
            thumbnailView.contentTintColor = nil
            return
        }
        thumbnailView.image = NSImage(
            systemSymbolName: "photo",
            accessibilityDescription: L10n.t("图像", "Image")
        )
        thumbnailView.contentTintColor = .tertiaryLabelColor
    }
}

/// 两个缩略图浏览器共用的 collection view：把键盘 / 双击交给控制器处理。
final class ThumbnailBrowserCollectionView: NSCollectionView {
    var onKeyDown: ((NSEvent) -> Bool)?
    var onMouseDown: ((NSEvent) -> Bool)?

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if onMouseDown?(event) == true { return }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) == true { return }
        super.keyDown(with: event)
    }

    override func selectAll(_ sender: Any?) {
        guard let current = selectionIndexPaths.first else { return }
        selectItems(at: [current], scrollPosition: [])
    }
}

/// Filmstrip / Grid 的共享状态机：图片列表、单选、index 查找和缩略图数据源。
/// 子类只提供布局、cell、键盘和滚动策略。
class ThumbnailBrowserViewController: NSViewController, NSCollectionViewDataSource, NSCollectionViewDelegate {
    var onSelectImage: ((ImageItem) -> Void)?
    var onContextMenu: ((ImageItem, NSEvent) -> NSMenu?)?

    let thumbnailProvider: ThumbnailProvider
    let scrollView = NSScrollView()
    let collectionView = ThumbnailBrowserCollectionView()

    private(set) var images: [ImageItem] = []
    private var cellIdentifier = NSUserInterfaceItemIdentifier("")
    private var suppressSelectionCallback = false

    init(thumbnailProvider: ThumbnailProvider) {
        self.thumbnailProvider = thumbnailProvider
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    /// 子类在 `loadView` 里配置好 layout 后调用。
    func installCollectionView(
        layout: NSCollectionViewLayout,
        cellType: NSCollectionViewItem.Type,
        identifier: NSUserInterfaceItemIdentifier
    ) {
        cellIdentifier = identifier
        collectionView.collectionViewLayout = layout
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = false
        collectionView.allowsEmptySelection = true
        collectionView.backgroundColors = [.clear]
        collectionView.register(cellType, forItemWithIdentifier: identifier)
        scrollView.documentView = collectionView
    }

    // MARK: - 数据与选中

    /// 只换图片列表，不处理选中；调用方通常在更新布局后再 `applySelection`。
    func setImages(_ images: [ImageItem]) {
        self.images = images
        suppressSelectionCallback = true
        collectionView.reloadData()
        suppressSelectionCallback = false
    }

    func applySelection(_ selected: ImageItem?) {
        guard let selected, let index = index(of: selected) else {
            suppressSelectionCallback = true
            collectionView.deselectAll(nil)
            suppressSelectionCallback = false
            return
        }
        select(index: index, notify: false)
    }

    func clearImages() {
        images = []
        suppressSelectionCallback = true
        collectionView.reloadData()
        collectionView.deselectAll(nil)
        suppressSelectionCallback = false
    }

    var currentItem: ImageItem? {
        guard let index = collectionView.selectionIndexPaths.first?.item,
              images.indices.contains(index)
        else { return nil }
        return images[index]
    }

    func index(of item: ImageItem) -> Int? {
        images.firstIndex { $0.isSameFile(as: item) }
    }

    func select(item: ImageItem, notify: Bool = true) {
        guard let index = index(of: item) else { return }
        select(index: index, notify: notify)
    }

    func selectRelative(offset: Int) {
        guard !images.isEmpty else { return }
        let current = collectionView.selectionIndexPaths.first?.item
        let target: Int
        if let current {
            target = min(max(current + offset, 0), images.count - 1)
        } else {
            target = offset >= 0 ? 0 : images.count - 1
        }
        select(index: target, notify: true)
    }

    func select(index: Int, notify: Bool) {
        guard images.indices.contains(index) else { return }
        if collectionView.selectionIndexPaths.first?.item == index {
            // 换目录后同一个索引可能仍然处于选中态，但滚动位置已经变了。
            revealSelection(index)
            if notify { onSelectImage?(images[index]) }
            return
        }

        suppressSelectionCallback = true
        // selectItems 是追加选中；先清空才能保持单选。
        let indexPath = IndexPath(item: index, section: 0)
        collectionView.deselectAll(nil)
        collectionView.selectItems(at: [indexPath], scrollPosition: scrollPositionForSelection)
        suppressSelectionCallback = false
        revealSelection(index)

        if notify { onSelectImage?(images[index]) }
    }

    func reloadThumbnails() {
        collectionView.reloadData()
    }

    func focus() {
        guard !images.isEmpty else { return }
        prepareForFocus()
        view.window?.makeFirstResponder(collectionView)
    }

    // MARK: - 子类钩子

    /// 选中后的滚动方式：胶片条横向最近边缘，网格自己按布局属性滚动。
    var scrollPositionForSelection: NSCollectionView.ScrollPosition { [] }
    func revealSelection(_ index: Int) {}
    func prepareForFocus() {}

    // MARK: - NSCollectionViewDataSource / Delegate

    final func collectionView(
        _ collectionView: NSCollectionView,
        numberOfItemsInSection section: Int
    ) -> Int {
        images.count
    }

    final func collectionView(
        _ collectionView: NSCollectionView,
        itemForRepresentedObjectAt indexPath: IndexPath
    ) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: cellIdentifier, for: indexPath)
        guard let cell = item as? ThumbnailBrowserItem, images.indices.contains(indexPath.item) else {
            return item
        }
        cell.configure(with: images[indexPath.item], provider: thumbnailProvider)
        cell.onContextMenu = { [weak self] event in
            guard let self else { return nil }
            return self.onContextMenu?(self.images[indexPath.item], event)
        }
        return cell
    }

    final func collectionView(
        _ collectionView: NSCollectionView,
        didSelectItemsAt indexPaths: Set<IndexPath>
    ) {
        guard !suppressSelectionCallback,
              let indexPath = indexPaths.first,
              images.indices.contains(indexPath.item)
        else { return }
        onSelectImage?(images[indexPath.item])
    }
}
