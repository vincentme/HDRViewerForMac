import AppKit

/// 图像区下方的胶片条：显示当前目录的直接图片，点击切换预览。
final class FilmstripViewController: ThumbnailBrowserViewController {
    var onToggleCollapse: (() -> Void)?
    var onTogglePlayback: (() -> Void)?
    var onPreviousFrame: (() -> Void)?
    var onNextFrame: (() -> Void)?

    private let titleLabel = NSTextField(labelWithString: L10n.t("胶片", "Filmstrip"))
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")
    private let collapseButton = NSButton()

    private var isCollapsed = false
    /// 视图隐藏 / 折叠时收到选中变化，等重新可见后再滚动。
    private var pendingRevealIndex: Int?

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

        installCollectionView(
            layout: layout,
            cellType: FilmstripItem.self,
            identifier: FilmstripItem.identifier
        )
        collectionView.onKeyDown = { [weak self] event in
            guard let self else { return false }
            switch event.keyCode {
            case KeyCode.leftArrow:
                self.selectRelative(offset: -1)
            case KeyCode.rightArrow:
                self.selectRelative(offset: 1)
            case KeyCode.space:
                self.onTogglePlayback?()
            case KeyCode.comma:
                self.onPreviousFrame?()
            case KeyCode.period:
                self.onNextFrame?()
            default:
                return false
            }
            return true
        }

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
        revealPendingSelectionIfPossible()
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
        subtitleLabel.stringValue = folderName.map { "\($0) · \(L10n.photos(images.count))" } ?? ""
        setImages(images)
        setHint(images.isEmpty ? emptyHint : nil)
        updateCollectionFrame()
        applySelection(selected)
    }

    func clear() {
        subtitleLabel.stringValue = ""
        clearImages()
        setHint(nil)
        updateCollectionFrame()
    }

    override var scrollPositionForSelection: NSCollectionView.ScrollPosition {
        .nearestHorizontalEdge
    }

    /// `selectItems` 的滚动参数在手动管理 frame 的 collection view 上不生效，
    /// 这里按布局属性直接滚动 clip；隐藏 / 折叠时先记下索引，等可见再滚。
    override func revealSelection(_ index: Int) {
        pendingRevealIndex = index
        revealPendingSelectionIfPossible()
    }

    /// 从 zen / 折叠恢复、或进入网格时把当前选中项滚进可视区。
    func revealCurrentSelection() {
        if let index = collectionView.selectionIndexPaths.first?.item {
            pendingRevealIndex = index
        }
        revealPendingSelectionIfPossible()
    }

    func setCollapsed(_ collapsed: Bool) {
        isCollapsed = collapsed
        subtitleLabel.isHidden = collapsed
        scrollView.isHidden = collapsed
        updateHintVisibility()
        updateCollapseButton(collapsed: collapsed)
        if !collapsed { revealCurrentSelection() }
    }

    private func revealPendingSelectionIfPossible() {
        guard let index = pendingRevealIndex,
              !view.isHidden,
              !scrollView.isHidden,
              view.window != nil,
              scrollView.contentView.bounds.width > 0,
              scrollView.contentView.bounds.height > 0,
              let attrs = collectionView.layoutAttributesForItem(
                  at: IndexPath(item: index, section: 0)
              )
        else { return }

        let clip = scrollView.contentView
        let currentX = clip.bounds.origin.x
        let visibleWidth = clip.bounds.width
        let margin: CGFloat = 8
        var targetX = currentX

        if attrs.frame.minX < currentX + margin {
            targetX = attrs.frame.minX - margin
        } else if attrs.frame.maxX > currentX + visibleWidth - margin {
            targetX = attrs.frame.maxX - visibleWidth + margin
        }

        let maxOffset = max(0, collectionView.bounds.width - visibleWidth)
        targetX = min(max(0, targetX), maxOffset)
        pendingRevealIndex = nil
        guard abs(targetX - currentX) > 0.5 else { return }

        clip.scroll(to: NSPoint(x: targetX, y: clip.bounds.origin.y))
        scrollView.reflectScrolledClipView(clip)
    }

    // MARK: - 内部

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

// MARK: - 单元格

private final class FilmstripItem: ThumbnailBrowserItem {
    static let identifier = NSUserInterfaceItemIdentifier("FilmstripItem")

    override var thumbnailPixelSize: CGFloat { 160 }
    override var showsPlaceholder: Bool { false }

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
