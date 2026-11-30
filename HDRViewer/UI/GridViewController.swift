import AppKit

/// 中间画布的网格总览：当前目录的直接图片，单选，双击/Return 进入单张。
///
/// 网格是覆盖在预览之上的独立层，胶片条仍然保留并同步选中；
/// 底部 section inset 会为悬浮胶片条让出空间。
final class GridViewController: ThumbnailBrowserViewController {
    var onOpenImage: ((ImageItem) -> Void)?
    var onExitGrid: (() -> Void)?

    private let titleLabel = NSTextField(labelWithString: L10n.t("网格", "Grid"))
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")
    private let flowLayout = NSCollectionViewFlowLayout()

    private var currentColumns = 1
    private var bottomOverlayInset: CGFloat = 0
    /// zen / 网格切换会改变可视宽度，等布局稳定后再把选中格滚回来。
    private var revealAfterLayout = false

    override func loadView() {
        view = ThemedBackgroundView()
        view.wantsLayer = true
        view.layer?.masksToBounds = true

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        subtitleLabel.font = .systemFont(ofSize: 11)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let header = NSStackView(views: [titleLabel, subtitleLabel])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 10
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)

        flowLayout.scrollDirection = .vertical
        flowLayout.minimumInteritemSpacing = GridLayout.itemSpacing
        flowLayout.minimumLineSpacing = GridLayout.itemSpacing
        flowLayout.sectionInset = NSEdgeInsets(
            top: 12,
            left: GridLayout.sectionInset,
            bottom: 20,
            right: GridLayout.sectionInset
        )

        installCollectionView(
            layout: flowLayout,
            cellType: GridItem.self,
            identifier: GridItem.identifier
        )
        collectionView.onKeyDown = { [weak self] event in
            guard let self else { return false }
            switch event.keyCode {
            case KeyCode.leftArrow:
                self.moveSelection(direction: .left)
            case KeyCode.rightArrow:
                self.moveSelection(direction: .right)
            case KeyCode.downArrow:
                self.moveSelection(direction: .down)
            case KeyCode.upArrow:
                self.moveSelection(direction: .up)
            case KeyCode.returnKey, KeyCode.keypadEnter:
                self.openSelection()
            case KeyCode.escape:
                self.onExitGrid?()
            default:
                return false
            }
            return true
        }
        collectionView.onMouseDown = { [weak self] event in
            guard let self, event.clickCount == 2 else { return false }
            let point = self.collectionView.convert(event.locationInWindow, from: nil)
            guard let indexPath = self.collectionView.indexPathForItem(at: point) else { return false }
            self.open(index: indexPath.item)
            return true
        }

        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.wantsLayer = true
        scrollView.layer?.masksToBounds = true
        scrollView.contentView.wantsLayer = true
        scrollView.contentView.layer?.masksToBounds = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        hintLabel.font = .systemFont(ofSize: 13)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.alignment = .center
        hintLabel.lineBreakMode = .byWordWrapping
        hintLabel.maximumNumberOfLines = 0
        hintLabel.isHidden = true
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hintLabel)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 22),
            header.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -22),

            scrollView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            hintLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            hintLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            hintLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32),
            hintLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -32)
        ])

        showPlaceholder(L10n.t("打开一个文件夹开始", "Open a folder to begin"))
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        updateLayoutMetrics()
        revealPendingSelectionIfPossible()
    }

    // MARK: - 数据入口

    /// 当前目录的直接图片；`selected` 通常是当前单张视图里的那张。
    func configure(
        folderName: String?,
        images: [ImageItem],
        selected: ImageItem?,
        emptyHint: String
    ) {
        titleLabel.stringValue = folderName.flatMap { $0.isEmpty ? nil : $0 }
            ?? L10n.t("网格", "Grid")

        let hasImages = !images.isEmpty
        subtitleLabel.stringValue = hasImages
            ? L10n.t("\(images.count) 张 · 双击打开", "\(images.count) photos · Double-click to open")
            : ""
        scrollView.isHidden = !hasImages
        hintLabel.isHidden = hasImages
        hintLabel.stringValue = hasImages ? "" : emptyHint

        setImages(images)
        updateLayoutMetrics()
        if selected == nil { revealAfterLayout = false }
        applySelection(selected)
    }

    /// 没有打开文件夹 / 正在扫描等占位状态。
    func showPlaceholder(_ text: String, folderName: String? = nil) {
        titleLabel.stringValue = folderName.flatMap { $0.isEmpty ? nil : $0 }
            ?? L10n.t("网格", "Grid")
        subtitleLabel.stringValue = ""
        scrollView.isHidden = true
        hintLabel.stringValue = text
        hintLabel.isHidden = false
        revealAfterLayout = false

        clearImages()
        updateLayoutMetrics()
    }

    #if DEBUG
    func debugMove(_ direction: String) {
        switch direction {
        case "up": moveSelection(direction: .up)
        case "down": moveSelection(direction: .down)
        case "left": moveSelection(direction: .left)
        case "right": moveSelection(direction: .right)
        default: break
        }
    }

    /// 调试用：只渲染网格层。窗口内容截图在暗色下会被已移除的 Metal
    /// 视图残留层污染，网格自身的亮/暗验收走这个入口。
    func debugCapture(to path: String) {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: path))
        NSLog("[HDRViewer] grid snapshot \(path) frame=\(view.frame) hidden=\(view.isHidden)")
    }
    #endif

    /// 从隐藏状态切回网格时强制重绘：视图隐藏期间 AppKit 可能没有为
    /// 它建立最新的 backing store，仅把 isHidden 改回 false 会留下一块黑区。
    func refreshDisplay() {
        view.needsDisplay = true
        scrollView.needsDisplay = true
        collectionView.needsDisplay = true
    }

    func setBottomOverlayInset(_ inset: CGFloat) {
        let inset = max(0, inset)
        guard abs(bottomOverlayInset - inset) > 0.5 else { return }
        bottomOverlayInset = inset
        updateLayoutMetrics()
        revealCurrentSelection()
    }

    // MARK: - 选中与键盘

    override var scrollPositionForSelection: NSCollectionView.ScrollPosition { [] }

    override func revealSelection(_ index: Int) {
        revealAfterLayout = true
        revealPendingSelectionIfPossible()
    }

    override func prepareForFocus() {
        revealCurrentSelection()
    }

    /// zen / 切换视图会改变列数和滚动范围，等布局落定后再把选中格滚回视野。
    func revealCurrentSelection() {
        guard collectionView.selectionIndexPaths.first != nil else { return }
        revealAfterLayout = true
        revealPendingSelectionIfPossible()
    }

    private func revealPendingSelectionIfPossible() {
        guard revealAfterLayout,
              let index = collectionView.selectionIndexPaths.first?.item,
              !view.isHidden,
              view.window != nil,
              scrollView.contentView.bounds.height > 0
        else { return }

        if reveal(index: index) {
            revealAfterLayout = false
        }
    }

    /// `selectItems` / `scrollToItems` 的 scrollPosition 在手动管理 frame 的
    /// collection view 上不生效，直接按布局属性滚动 clip，并预留底部悬浮
    /// 胶片条的高度，避免选中格滚到它后面。
    @discardableResult
    private func reveal(index: Int) -> Bool {
        guard let attrs = collectionView.layoutAttributesForItem(
            at: IndexPath(item: index, section: 0)
        ) else { return false }

        let clip = scrollView.contentView
        guard clip.bounds.height > 0, collectionView.bounds.width > 0 else { return false }
        let currentY = clip.bounds.origin.y
        let targetY = GridLayout.scrollOffset(
            itemFrame: attrs.frame,
            currentOffset: currentY,
            viewportHeight: clip.bounds.height,
            contentHeight: collectionView.bounds.height,
            bottomInset: bottomOverlayInset
        )
        guard abs(targetY - currentY) > 0.5 else { return true }
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: targetY))
        scrollView.reflectScrolledClipView(clip)
        return true
    }

    func moveSelection(direction: GridDirection) {
        let current = collectionView.selectionIndexPaths.first?.item
        guard let current else {
            if !images.isEmpty { select(index: 0, notify: true) }
            return
        }
        guard let target = GridLayout.targetIndex(
            from: current,
            direction: direction,
            count: images.count,
            columns: currentColumns
        ) else { return }
        select(index: target, notify: true)
    }

    private func openSelection() {
        guard let item = currentItem else { return }
        onOpenImage?(item)
    }

    private func open(index: Int) {
        guard index >= 0, index < images.count else { return }
        select(index: index, notify: false)
        onOpenImage?(images[index])
    }

    // MARK: - 布局

    private func updateLayoutMetrics() {
        let width = scrollView.contentView.bounds.width
        guard width > 0 else { return }

        let columns = GridLayout.columns(forWidth: width)
        let itemSize = GridLayout.itemSize(forWidth: width)
        if currentColumns != columns {
            currentColumns = columns
        }
        if abs(flowLayout.itemSize.width - itemSize.width) > 0.5
            || abs(flowLayout.itemSize.height - itemSize.height) > 0.5 {
            flowLayout.itemSize = itemSize
            flowLayout.invalidateLayout()
        }

        let bottomInset = 20 + bottomOverlayInset
        if abs(flowLayout.sectionInset.bottom - bottomInset) > 0.5 {
            flowLayout.sectionInset.bottom = bottomInset
            flowLayout.invalidateLayout()
        }

        updateCollectionFrame(width: width)
    }

    private func updateCollectionFrame(width: CGFloat) {
        guard width > 0 else { return }

        let rows = images.isEmpty
            ? 0
            : (images.count + currentColumns - 1) / currentColumns
        let contentHeight = flowLayout.sectionInset.top
            + flowLayout.sectionInset.bottom
            + CGFloat(rows) * flowLayout.itemSize.height
            + CGFloat(max(0, rows - 1)) * flowLayout.minimumLineSpacing
        let height = max(contentHeight, scrollView.contentView.bounds.height)
        let target = NSRect(x: 0, y: 0, width: width, height: height)
        if collectionView.frame != target {
            collectionView.frame = target
        }
    }
}

// MARK: - 单元格

private final class GridItem: ThumbnailBrowserItem {
    static let identifier = NSUserInterfaceItemIdentifier("GridItem")

    private let titleLabel = NSTextField(labelWithString: "")

    override var thumbnailPixelSize: CGFloat { 400 }

    override func loadView() {
        let container = GridCellView()
        view = container

        thumbnailView.imageScaling = .scaleProportionallyUpOrDown
        thumbnailView.imageAlignment = .alignCenter
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(thumbnailView)

        titleLabel.font = .systemFont(ofSize: 11)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(titleLabel)

        NSLayoutConstraint.activate([
            thumbnailView.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            thumbnailView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            thumbnailView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
            thumbnailView.bottomAnchor.constraint(equalTo: titleLabel.topAnchor, constant: -4),

            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            titleLabel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6),
            titleLabel.heightAnchor.constraint(equalToConstant: 14)
        ])
    }

    override var isSelected: Bool {
        didSet { (view as? GridCellView)?.setSelected(isSelected) }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        titleLabel.stringValue = ""
    }

    override func configure(with item: ImageItem, provider: ThumbnailProvider) {
        titleLabel.stringValue = item.url.lastPathComponent
        view.toolTip = item.url.path
        super.configure(with: item, provider: provider)
    }
}

private final class GridCellView: NSView {
    private var selected = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    func setSelected(_ selected: Bool) {
        guard self.selected != selected else { return }
        self.selected = selected
        updateAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        layer?.backgroundColor = (selected
            ? Theme.selectionFill.withAlphaComponent(0.18)
            : Theme.thumbnailFill).cgColor
        layer?.borderWidth = selected ? 2 : 0
        layer?.borderColor = selected ? Theme.accent.cgColor : nil
    }
}
