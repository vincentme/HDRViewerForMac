import AppKit

/// 图像区下方的胶片条：显示当前目录的直接图片，点击切换预览。
final class FilmstripViewController: NSViewController {
    var onSelectImage: ((ImageItem) -> Void)?
    var onToggleCollapse: (() -> Void)?
    var onTogglePlayback: (() -> Void)?
    var onPreviousFrame: (() -> Void)?
    var onNextFrame: (() -> Void)?

    private let titleLabel = NSTextField(labelWithString: L10n.t("胶片", "Filmstrip"))
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")
    private let collapseButton = NSButton()
    private let scrollView = NSScrollView()
    private let collectionView = FilmstripCollectionView()
    private let thumbnailProvider = ThumbnailProvider()

    private var images: [ImageItem] = []
    private var suppressSelectionCallback = false
    private var isCollapsed = false

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        view.layer?.masksToBounds = false
        // 浮在图像上：用一层柔和投影和背景分离。
        view.layer?.shadowColor = NSColor.black.cgColor
        view.layer?.shadowOpacity = 0.38
        view.layer?.shadowRadius = 20
        view.layer?.shadowOffset = NSSize(width: 0, height: -8)

        let glass = GlassSurfaceView(
            cornerRadius: 14,
            tint: Theme.panelGlassTint,
            fallbackMaterial: .popover
        )
        view.addSubview(glass)

        titleLabel.font = .systemFont(ofSize: 10.5, weight: .medium)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(titleLabel)

        subtitleLabel.font = .systemFont(ofSize: 10.5)
        subtitleLabel.textColor = .tertiaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingMiddle
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(subtitleLabel)

        collapseButton.isBordered = false
        collapseButton.bezelStyle = .inline
        collapseButton.imagePosition = .imageOnly
        collapseButton.contentTintColor = .tertiaryLabelColor
        collapseButton.target = self
        collapseButton.action = #selector(toggleCollapse(_:))
        collapseButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collapseButton)
        updateCollapseButton(collapsed: false)

        let layout = NSCollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = NSSize(width: 68, height: 68)
        layout.minimumInteritemSpacing = 8
        layout.minimumLineSpacing = 8
        layout.sectionInset = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)

        collectionView.collectionViewLayout = layout
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = false
        collectionView.allowsEmptySelection = true
        collectionView.backgroundColors = [.clear]
        collectionView.register(
            FilmstripItem.self,
            forItemWithIdentifier: FilmstripItem.identifier
        )
        collectionView.onPreviousImage = { [weak self] in
            self?.selectRelative(offset: -1)
        }
        collectionView.onNextImage = { [weak self] in
            self?.selectRelative(offset: 1)
        }
        collectionView.onTogglePlayback = { [weak self] in
            self?.onTogglePlayback?()
        }
        collectionView.onPreviousFrame = { [weak self] in
            self?.onPreviousFrame?()
        }
        collectionView.onNextFrame = { [weak self] in
            self?.onNextFrame?()
        }

        scrollView.documentView = collectionView
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        hintLabel.font = .systemFont(ofSize: 11.5)
        hintLabel.textColor = .tertiaryLabelColor
        hintLabel.alignment = .center
        hintLabel.isHidden = true
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hintLabel)

        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: view.topAnchor),
            glass.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            glass.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            titleLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),

            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 8),
            subtitleLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: collapseButton.leadingAnchor, constant: -8),

            collapseButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            collapseButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            collapseButton.widthAnchor.constraint(equalToConstant: 18),
            collapseButton.heightAnchor.constraint(equalToConstant: 18),

            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            hintLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            hintLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            hintLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
            hintLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16)
        ])

        // 收起时整条高度为 0，顶部 28pt 的约束允许被断开，避免 Auto Layout 冲突
        let scrollTop = scrollView.topAnchor.constraint(equalTo: view.topAnchor, constant: 28)
        scrollTop.priority = .defaultHigh
        scrollTop.isActive = true
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        view.layer?.shadowPath = CGPath(
            roundedRect: view.bounds,
            cornerWidth: 14,
            cornerHeight: 14,
            transform: nil
        )
        updateLayoutMetrics()
        updateCollectionFrame()
    }

    // MARK: - 数据入口

    /// 切换当前目录的图片；`selected` 是要选中的那张（通常是上次查看的）。
    /// `emptyHint` 用于目录没有直接图片时的提示。
    func configure(
        folderName: String?,
        images: [ImageItem],
        selected: ImageItem?,
        emptyHint: String = L10n.t("当前目录没有直接图片", "No direct images in this folder")
    ) {
        self.images = images
        subtitleLabel.stringValue = folderName.map { "\($0) · \(L10n.photos(images.count))" } ?? ""

        suppressSelectionCallback = true
        collectionView.reloadData()
        suppressSelectionCallback = false

        setHint(images.isEmpty ? emptyHint : nil)
        updateCollectionFrame()

        if let selected, let index = images.firstIndex(where: { $0.url == selected.url }) {
            select(index: index, notify: false)
        } else {
            suppressSelectionCallback = true
            collectionView.deselectAll(nil)
            suppressSelectionCallback = false
        }
    }

    func clear() {
        images = []
        subtitleLabel.stringValue = ""
        suppressSelectionCallback = true
        collectionView.reloadData()
        collectionView.deselectAll(nil)
        suppressSelectionCallback = false
        setHint(nil)
        updateCollectionFrame()
    }

    func select(item: ImageItem, notify: Bool = true) {
        let index = images.firstIndex(where: {
            $0.url == item.url || ($0.fileID != nil && $0.fileID == item.fileID)
        })
        guard let index else { return }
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

    var currentItem: ImageItem? {
        guard let index = collectionView.selectionIndexPaths.first?.item, index < images.count else {
            return nil
        }
        return images[index]
    }

    /// 把键盘焦点交给胶片条，随后 ←/→ 可直接切图。
    func focus() {
        guard !images.isEmpty else { return }
        view.window?.makeFirstResponder(collectionView)
    }

    func setCollapsed(_ collapsed: Bool) {
        isCollapsed = collapsed
        subtitleLabel.isHidden = collapsed
        scrollView.isHidden = collapsed
        updateHintVisibility()
        updateCollapseButton(collapsed: collapsed)
    }

    // MARK: - 缩略图缓存

    /// 供窗口底图使用：给当前图像生成一张稍大的模糊源图。
    func backdropThumbnail(for item: ImageItem, completion: @escaping (NSImage?) -> Void) {
        thumbnailProvider.thumbnail(for: item, maxPixelSize: 320, completion: completion)
    }

    func thumbnailCacheSize(completion: @escaping (Int64) -> Void) {
        thumbnailProvider.diskCacheSize(completion: completion)
    }

    func clearThumbnailDiskCache(completion: @escaping (Int64) -> Void) {
        thumbnailProvider.clearDiskCache { [weak self] released in
            self?.collectionView.reloadData()
            completion(released)
        }
    }

    func removeAllThumbnails() {
        thumbnailProvider.removeAll()
        collectionView.reloadData()
    }

    // MARK: - 内部

    private func select(index: Int, notify: Bool) {
        guard index >= 0, index < images.count else { return }
        suppressSelectionCallback = true
        // selectItems 是「追加」而不是「替换」，先清空，否则会变成多选，
        // 下次按键读到的仍是旧索引，来回跳。
        collectionView.deselectAll(nil)
        let path = IndexPath(item: index, section: 0)
        collectionView.selectItems(at: [path], scrollPosition: .nearestHorizontalEdge)
        suppressSelectionCallback = false
        if notify {
            onSelectImage?(images[index])
        }
    }

    private func setHint(_ text: String?) {
        hintLabel.stringValue = text ?? ""
        updateHintVisibility()
    }

    private func updateHintVisibility() {
        hintLabel.isHidden = isCollapsed || hintLabel.stringValue.isEmpty
    }

    private func updateLayoutMetrics() {
        guard let layout = collectionView.collectionViewLayout as? NSCollectionViewFlowLayout else { return }
        let preference = ViewPreferences.thumbnailSize
        // medium 跟随条高（默认行为）；small/large 用固定档位。
        let side: CGFloat
        switch preference {
        case .medium:
            side = max(44, scrollView.contentView.bounds.height - 16)
        case .small, .large:
            // 固定档位不能超过条高，否则缩略图会被裁掉
            side = min(preference.side, max(44, scrollView.contentView.bounds.height - 16))
        }
        guard abs(layout.itemSize.height - side) > 0.5 else { return }
        layout.itemSize = NSSize(width: side, height: side)
        layout.invalidateLayout()
    }

    func applyThumbnailSizePreference() {
        updateLayoutMetrics()
        collectionView.reloadData()
    }

    private func updateCollectionFrame() {
        let height = scrollView.contentView.bounds.height
        let contentWidth = collectionView.collectionViewLayout?.collectionViewContentSize.width ?? 0
        let width = max(contentWidth, scrollView.contentView.bounds.width)
        guard height > 0, width > 0 else { return }
        collectionView.frame = NSRect(x: 0, y: 0, width: width, height: height)
    }

    private func updateCollapseButton(collapsed: Bool) {
        let name = collapsed ? "chevron.up" : "chevron.down"
        collapseButton.image = NSImage(
            systemSymbolName: name,
            accessibilityDescription: collapsed
                ? L10n.t("展开胶片条", "Expand filmstrip")
                : L10n.t("收起胶片条", "Collapse filmstrip")
        )
        collapseButton.toolTip = collapsed
            ? L10n.t("展开胶片条", "Expand filmstrip")
            : L10n.t("收起胶片条", "Collapse filmstrip")
    }

    @objc private func toggleCollapse(_ sender: Any?) {
        onToggleCollapse?()
    }
}

// MARK: - 数据源与选中

extension FilmstripViewController: NSCollectionViewDataSource, NSCollectionViewDelegate {
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        images.count
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        itemForRepresentedObjectAt indexPath: IndexPath
    ) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: FilmstripItem.identifier, for: indexPath)
        guard let cell = item as? FilmstripItem, indexPath.item < images.count else { return item }
        cell.configure(with: images[indexPath.item], provider: thumbnailProvider)
        return cell
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        didSelectItemsAt indexPaths: Set<IndexPath>
    ) {
        guard !suppressSelectionCallback,
              let indexPath = indexPaths.first,
              indexPath.item < images.count
        else { return }
        onSelectImage?(images[indexPath.item])
    }
}

// MARK: - 单元格与键盘

private final class FilmstripItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("FilmstripItem")

    private let thumbnailView = NSImageView()
    private var representedURL: URL?

    override func loadView() {
        let container = FilmstripItemView()
        container.onAppearanceChange = { [weak self] in
            self?.updateAppearance()
        }
        view = container
        view.wantsLayer = true
        view.layer?.cornerRadius = 6
        view.layer?.masksToBounds = true

        thumbnailView.imageScaling = .scaleProportionallyUpOrDown
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(thumbnailView)

        NSLayoutConstraint.activate([
            thumbnailView.topAnchor.constraint(equalTo: view.topAnchor),
            thumbnailView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            thumbnailView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            thumbnailView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        updateAppearance()
    }

    override var isSelected: Bool {
        didSet { updateAppearance() }
    }

    func configure(with item: ImageItem, provider: ThumbnailProvider) {
        representedURL = item.url
        thumbnailView.image = nil
        provider.thumbnail(for: item, maxPixelSize: 160) { [weak self] image in
            guard let self, self.representedURL == item.url else { return }
            self.thumbnailView.image = image
        }
    }

    private func updateAppearance() {
        view.layer?.borderWidth = isSelected ? 2 : 0
        view.layer?.borderColor = isSelected
            ? Theme.accent.cgColor
            : nil
        view.layer?.backgroundColor = Theme.thumbnailFill.cgColor
    }
}

private final class FilmstripItemView: NSView {
    var onAppearanceChange: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }
}

private final class FilmstripCollectionView: NSCollectionView {
    var onPreviousImage: (() -> Void)?
    var onNextImage: (() -> Void)?
    var onTogglePlayback: (() -> Void)?
    var onPreviousFrame: (() -> Void)?
    var onNextFrame: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: // ←
            onPreviousImage?()
        case 124: // →
            onNextImage?()
        case 49: // 空格
            onTogglePlayback?()
        case 43: // ,
            onPreviousFrame?()
        case 47: // .
            onNextFrame?()
        default:
            super.keyDown(with: event)
        }
    }
}
