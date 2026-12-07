import AppKit

struct ThumbnailSection {
    let title: String
    let images: [ImageItem]
    let totalCount: Int
    let isCollapsed: Bool
    let groupKey: String?

    init(
        title: String,
        images: [ImageItem],
        totalCount: Int? = nil,
        isCollapsed: Bool = false,
        groupKey: String? = nil
    ) {
        self.title = title
        self.images = images
        self.totalCount = totalCount ?? images.count
        self.isCollapsed = isCollapsed
        self.groupKey = groupKey
    }
}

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

    func configure(
        with item: ImageItem,
        provider: ThumbnailProvider,
        rotationQuarterTurns: Int = 0
    ) {
        representedURL = item.url
        thumbnailView.setAccessibilityRole(.image)
        thumbnailView.setAccessibilityLabel(item.url.lastPathComponent)
        view.setAccessibilityLabel(item.url.lastPathComponent)
        setPlaceholderImage()
        provider.thumbnail(for: item, maxPixelSize: thumbnailPixelSize) { [weak self] image in
            guard let self, self.representedURL == item.url, let image else { return }
            self.thumbnailView.image = rotationQuarterTurns == 0
                ? image
                : image.rotatedByQuarterTurns(rotationQuarterTurns)
            self.thumbnailView.contentTintColor = nil
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        representedURL = nil
        view.toolTip = nil
        thumbnailView.setAccessibilityLabel(nil)
        view.setAccessibilityLabel(nil)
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
    var onMagnify: ((CGFloat) -> Void)?
    /// 返回 true 表示全选已由子类处理（网格多选）；nil 保持单选语义。
    var onSelectAll: (() -> Bool)?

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

    override func magnify(with event: NSEvent) {
        onMagnify?(event.magnification)
    }

    override func selectAll(_ sender: Any?) {
        if onSelectAll?() == true { return }
        guard let current = selectionIndexPaths.first else { return }
        selectItems(at: [current], scrollPosition: [])
    }
}

/// Filmstrip / Grid 的共享状态机：图片列表、单选、index 查找和缩略图数据源。
/// 子类只提供布局、cell、键盘和滚动策略。
class ThumbnailBrowserViewController: NSViewController, NSCollectionViewDataSource, NSCollectionViewDelegate {
    var onSelectImage: ((ImageItem) -> Void)?
    var onContextMenu: ((ImageItem, NSEvent) -> NSMenu?)?
    /// 按图片读取非破坏旋转；cell 配置缩略图时应用。
    var rotationProvider: ((ImageItem) -> Int)?

    let thumbnailProvider: ThumbnailProvider
    let scrollView = NSScrollView()
    let collectionView = ThumbnailBrowserCollectionView()

    private(set) var images: [ImageItem] = []
    private(set) var sections: [ThumbnailSection] = []
    private var sectionsSignature: UInt64?
    private var cellIdentifier = NSUserInterfaceItemIdentifier("")
    private var suppressSelectionCallback = false
    /// 多选时的“主项”：最近一次点击 / 键盘选中的项；单选时与选中项一致。
    /// 换图、滚动定位和右键菜单都以它为准，而不是依赖 Set 的遍历顺序。
    private(set) var anchorIndex: Int?
    /// 鼠标按下命中的扁平索引；`didSelectItemsAt` 用它确定主项。
    /// 由子类在 `super.mouseDown` 之前写入。
    var pendingClickIndex: Int?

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
        identifier: NSUserInterfaceItemIdentifier,
        allowsMultipleSelection: Bool = false
    ) {
        cellIdentifier = identifier
        collectionView.collectionViewLayout = layout
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = allowsMultipleSelection
        collectionView.allowsEmptySelection = true
        collectionView.backgroundColors = [.clear]
        collectionView.register(cellType, forItemWithIdentifier: identifier)
        scrollView.documentView = collectionView
    }

    // MARK: - 数据与选中

    /// 只换图片列表，不处理选中；调用方通常在更新布局后再 `applySelection`。
    func setImages(_ images: [ImageItem]) {
        setSections([ThumbnailSection(title: "", images: images)])
    }

    /// 分组网格使用；`images` 始终是各 section 的扁平化结果。
    /// 内容完全一致时跳过 reloadData：排序/日期回填后重复配置不会重建可见 cell。
    func setSections(_ sections: [ThumbnailSection]) {
        let signature = Self.signature(of: sections)
        if signature == sectionsSignature, sections.count == self.sections.count {
            self.sections = sections
            return
        }
        sectionsSignature = signature
        self.sections = sections
        images = sections.flatMap(\.images)
        suppressSelectionCallback = true
        collectionView.reloadData()
        suppressSelectionCallback = false
    }

    func applySelection(_ selected: ImageItem?) {
        guard let selected, let index = index(of: selected) else {
            suppressSelectionCallback = true
            collectionView.deselectAll(nil)
            suppressSelectionCallback = false
            anchorIndex = nil
            return
        }
        select(index: index, notify: false)
    }

    func clearImages() {
        images = []
        sections = []
        sectionsSignature = nil
        anchorIndex = nil
        pendingClickIndex = nil
        suppressSelectionCallback = true
        collectionView.reloadData()
        collectionView.deselectAll(nil)
        suppressSelectionCallback = false
    }

    /// 廉价的 section 指纹：标题、数量、折叠态和每张图的 cacheKey。
    private static func signature(of sections: [ThumbnailSection]) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for section in sections {
            for byte in section.title.utf8 {
                hash = (hash ^ UInt64(byte)) &* 0x1000_0000_01b3
            }
            hash = (hash ^ UInt64(section.images.count)) &* 0x1000_0000_01b3
            hash = (hash ^ UInt64(section.totalCount)) &* 0x1000_0000_01b3
            hash = (hash ^ (section.isCollapsed ? 1 : 0)) &* 0x1000_0000_01b3
            for image in section.images {
                for byte in image.cacheKey.utf8 {
                    hash = (hash ^ UInt64(byte)) &* 0x1000_0000_01b3
                }
                // cacheKey 只看文件身份，改名后不变；路径一并计入，改名要刷新 cell。
                for byte in image.url.path.utf8 {
                    hash = (hash ^ UInt64(byte)) &* 0x1000_0000_01b3
                }
            }
        }
        return hash
    }

    var currentItem: ImageItem? {
        guard let index = currentFlatIndex, images.indices.contains(index) else { return nil }
        return images[index]
    }

    /// 主项：多选时是最近一次点击的那张；单选时就是选中的那张。
    var currentFlatIndex: Int? {
        if let anchorIndex,
           images.indices.contains(anchorIndex),
           let path = indexPath(forFlatIndex: anchorIndex),
           collectionView.selectionIndexPaths.contains(path) {
            return anchorIndex
        }
        guard let indexPath = collectionView.selectionIndexPaths.first else { return nil }
        return flatIndex(for: indexPath)
    }

    /// 当前选中的全部图片，按列表顺序（不是 Set 的遍历顺序）。
    var selectedItems: [ImageItem] {
        collectionView.selectionIndexPaths
            .compactMap { flatIndex(for: $0) }
            .sorted()
            .compactMap { images.indices.contains($0) ? images[$0] : nil }
    }

    func selectionContains(_ item: ImageItem) -> Bool {
        collectionView.selectionIndexPaths.contains { path in
            image(at: path).map { $0.isSameFile(as: item) } ?? false
        }
    }

    func flatIndex(for indexPath: IndexPath) -> Int? {
        guard sections.indices.contains(indexPath.section),
              sections[indexPath.section].images.indices.contains(indexPath.item)
        else { return nil }
        return sections[..<indexPath.section].reduce(0) { $0 + $1.images.count }
            + indexPath.item
    }

    func indexPath(forFlatIndex index: Int) -> IndexPath? {
        guard index >= 0 else { return nil }
        var offset = 0
        for (sectionIndex, section) in sections.enumerated() {
            let next = offset + section.images.count
            if index < next {
                return IndexPath(item: index - offset, section: sectionIndex)
            }
            offset = next
        }
        return nil
    }

    func image(at indexPath: IndexPath) -> ImageItem? {
        guard sections.indices.contains(indexPath.section),
              sections[indexPath.section].images.indices.contains(indexPath.item)
        else { return nil }
        return sections[indexPath.section].images[indexPath.item]
    }

    func index(of item: ImageItem) -> Int? {
        images.firstIndex { $0.isSameFile(as: item) }
    }

    func select(item: ImageItem, notify: Bool = true) {
        guard let index = index(of: item) else { return }
        select(index: index, notify: notify)
    }

    /// 确保某张图处于选中态并成为主项，但不折叠已有的多选。
    /// `showImage` 会把画面同步回浏览器，若在这里清空多选，
    /// 用户每次 ⇧ / ⌘ 点选都会被自己的同步逻辑立刻打回单选。
    func ensureSelected(_ item: ImageItem) {
        guard let index = index(of: item),
              let path = indexPath(forFlatIndex: index)
        else { return }
        if collectionView.selectionIndexPaths.contains(path) {
            anchorIndex = index
            return
        }
        select(index: index, notify: false)
    }

    /// 幻灯片播放到当前目录之外的子文件夹图片时，清掉列表里的旧选中，
    /// 避免胶片条 / 网格显示一张与画面不符的高亮。
    func clearSelection() {
        guard currentFlatIndex != nil else { return }
        suppressSelectionCallback = true
        collectionView.deselectAll(nil)
        suppressSelectionCallback = false
        anchorIndex = nil
    }

    func selectRelative(offset: Int) {
        guard !images.isEmpty else { return }
        let current = currentFlatIndex
        let target: Int
        if let current {
            target = min(max(current + offset, 0), images.count - 1)
        } else {
            target = offset >= 0 ? 0 : images.count - 1
        }
        select(index: target, notify: true)
    }

    func selectBoundary(last: Bool) {
        guard !images.isEmpty else { return }
        select(index: last ? images.count - 1 : 0, notify: true)
    }

    func select(index: Int, notify: Bool) {
        guard images.indices.contains(index),
              let indexPath = indexPath(forFlatIndex: index)
        else { return }
        if currentFlatIndex == index {
            // 换目录后同一个索引可能仍然处于选中态，但滚动位置已经变了。
            revealSelection(index)
            if notify { onSelectImage?(images[index]) }
            return
        }

        suppressSelectionCallback = true
        // selectItems 是追加选中；先清空才能保持单选。
        collectionView.deselectAll(nil)
        collectionView.selectItems(at: [indexPath], scrollPosition: scrollPositionForSelection)
        suppressSelectionCallback = false
        anchorIndex = index
        revealSelection(index)

        if notify { onSelectImage?(images[index]) }
    }

    func reloadThumbnail(for item: ImageItem) {
        guard let index = index(of: item),
              let indexPath = indexPath(forFlatIndex: index)
        else { return }
        let selected = currentFlatIndex
        let selectedSet = collectionView.selectionIndexPaths
        collectionView.reloadItems(at: [indexPath])
        restoreSelectionAfterReload(selected, previouslySelected: selectedSet)
    }

    func reloadThumbnails() {
        let selected = currentFlatIndex
        let selectedSet = collectionView.selectionIndexPaths
        collectionView.reloadData()
        restoreSelectionAfterReload(selected, previouslySelected: selectedSet)
    }

    /// `reloadData` / `reloadItems` 会清掉当前选中（AppKit 不保留该状态）。
    /// 按扁平索引恢复，否则下一次方向键会从「无选中」重新开始，直接跳回目录第一张。
    /// 多选时其余选中项也按索引一并恢复。
    func restoreSelectionAfterReload(
        _ index: Int?,
        previouslySelected: Set<IndexPath> = []
    ) {
        guard collectionView.selectionIndexPaths.isEmpty else { return }
        var paths = Set(previouslySelected.compactMap { flatIndex(for: $0) }
            .compactMap { indexPath(forFlatIndex: $0) })
        if let index, let path = indexPath(forFlatIndex: index) {
            paths.insert(path)
        }
        guard !paths.isEmpty else { return }
        suppressSelectionCallback = true
        collectionView.selectItems(at: paths, scrollPosition: [])
        suppressSelectionCallback = false
    }

    func focus() {
        guard !images.isEmpty else { return }
        prepareForFocus()
        view.window?.makeFirstResponder(collectionView)
    }

    /// 全选当前列表；单选视图也保持单选语义（只选主项）。
    func selectAllItems() {
        guard !images.isEmpty else { return }
        let paths: Set<IndexPath>
        if collectionView.allowsMultipleSelection {
            paths = Set(images.indices.compactMap { indexPath(forFlatIndex: $0) })
            anchorIndex = currentFlatIndex ?? paths.first.flatMap { flatIndex(for: $0) }
        } else if let current = collectionView.selectionIndexPaths.first {
            paths = [current]
        } else {
            paths = Set([indexPath(forFlatIndex: 0)].compactMap { $0 })
        }
        guard !paths.isEmpty else { return }
        suppressSelectionCallback = true
        collectionView.selectItems(at: paths, scrollPosition: [])
        suppressSelectionCallback = false
    }

    /// 普通单击（无 ⌘ / ⇧）：和访达一致，只留被点的那张。
    /// `NSCollectionView` 在 `allowsMultipleSelection` 下不会自动折叠多选，
    /// 且点击已选项不会触发 `didSelect`，所以要在 `mouseDown` 里先处理。
    /// 返回是否真的折叠过（调用方据此决定要不要主动同步画面）。
    @discardableResult
    func collapseSelection(to index: Int) -> Bool {
        guard collectionView.allowsMultipleSelection,
              collectionView.selectionIndexPaths.count > 1,
              let path = indexPath(forFlatIndex: index)
        else { return false }
        suppressSelectionCallback = true
        collectionView.deselectAll(nil)
        collectionView.selectItems(at: [path], scrollPosition: [])
        suppressSelectionCallback = false
        anchorIndex = index
        return true
    }

    // MARK: - 子类钩子

    /// 选中后的滚动方式：胶片条横向最近边缘，网格自己按布局属性滚动。
    var scrollPositionForSelection: NSCollectionView.ScrollPosition { [] }
    func revealSelection(_ index: Int) {}
    func prepareForFocus() {}

    // MARK: - NSCollectionViewDataSource / Delegate

    final func numberOfSections(in collectionView: NSCollectionView) -> Int {
        sections.count
    }

    final func collectionView(
        _ collectionView: NSCollectionView,
        numberOfItemsInSection section: Int
    ) -> Int {
        guard sections.indices.contains(section) else { return 0 }
        return sections[section].images.count
    }

    final func collectionView(
        _ collectionView: NSCollectionView,
        itemForRepresentedObjectAt indexPath: IndexPath
    ) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: cellIdentifier, for: indexPath)
        guard let cell = item as? ThumbnailBrowserItem,
              let image = image(at: indexPath)
        else {
            return item
        }
        cell.configure(
            with: image,
            provider: thumbnailProvider,
            rotationQuarterTurns: rotationProvider?(image) ?? 0
        )
        cell.onContextMenu = { [weak self] event in
            guard let self else { return nil }
            return self.onContextMenu?(image, event)
        }
        return cell
    }

    final func collectionView(
        _ collectionView: NSCollectionView,
        didSelectItemsAt indexPaths: Set<IndexPath>
    ) {
        guard !suppressSelectionCallback else { return }
        // 多选时灰掉的主项：点击命中的那张优先，否则取本次新增的选中。
        // ⇧ 连选一次会带回整个范围，主项与画面都必须落在被点的那张上。
        let clicked = pendingClickIndex
        pendingClickIndex = nil
        if let clicked, images.indices.contains(clicked) {
            anchorIndex = clicked
        } else if let index = indexPaths.first.flatMap({ flatIndex(for: $0) }) {
            anchorIndex = index
        }
        guard let index = currentFlatIndex, images.indices.contains(index) else { return }
        onSelectImage?(images[index])
    }

    final func collectionView(
        _ collectionView: NSCollectionView,
        didDeselectItemsAt indexPaths: Set<IndexPath>
    ) {
        guard !suppressSelectionCallback, !indexPaths.isEmpty else { return }
        // 只有被取消的那一项就是主项时，主项才需要让位。
        guard let anchorIndex,
              indexPaths.contains(where: { flatIndex(for: $0) == anchorIndex })
        else { return }
        self.anchorIndex = collectionView.selectionIndexPaths.first.flatMap { flatIndex(for: $0) }
    }
}

extension NSImage {
    /// 顺时针旋转 90° × turns，返回新的位图；用于胶片条 / 网格缩略图。
    func rotatedByQuarterTurns(_ quarterTurns: Int) -> NSImage {
        let turns = quarterTurns.normalizedQuarterTurns
        guard turns != 0 else { return self }
        let sourceSize = size
        let targetSize = turns % 2 == 1
            ? NSSize(width: sourceSize.height, height: sourceSize.width)
            : sourceSize
        let result = NSImage(size: targetSize)
        result.lockFocus()
        let transform = NSAffineTransform()
        transform.translateX(by: targetSize.width / 2, yBy: targetSize.height / 2)
        transform.rotate(byDegrees: CGFloat(-90 * turns))
        transform.translateX(by: -sourceSize.width / 2, yBy: -sourceSize.height / 2)
        transform.concat()
        draw(
            in: NSRect(origin: .zero, size: sourceSize),
            from: .zero,
            operation: .copy,
            fraction: 1
        )
        result.unlockFocus()
        return result
    }
}
