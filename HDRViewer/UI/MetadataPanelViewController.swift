import AppKit

/// 侧边栏下半部分：当前图像的文件与图像参数。
///
/// 第 1 期先接上已有的 `ImageMetadata`（尺寸、位深、色彩空间、headroom、帧数与方向），
/// EXIF 采集信息在第 3 期由 `MetadataSummary` 追加一组，面板本身不需要改结构。
final class MetadataPanelViewController: NSViewController {
    private let headerLabel = NSTextField(labelWithString: L10n.t("信息", "Info"))
    private let zoomLabel = NSTextField(labelWithString: "")
    private let glassView = GlassSurfaceView(
        cornerRadius: 0,
        tint: Theme.panelGlassTint,
        fallbackMaterial: .sidebar
    )
    private lazy var copyButton: NSButton = {
        let button = NSButton()
        button.isBordered = false
        button.bezelStyle = .inline
        button.imagePosition = .imageOnly
        button.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: L10n.t("复制全部信息", "Copy all info"))
        button.contentTintColor = .secondaryLabelColor
        button.target = self
        button.action = #selector(copyAll)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.toolTip = L10n.t("复制全部信息", "Copy all info")
        return button
    }()
    private let scrollView = NSScrollView()
    private let documentView = FlippedView()
    private let contentStack = NSStackView()

    private let histogramTitleLabel = NSTextField(labelWithString: L10n.t("直方图", "Histogram"))
    private let histogramModeControl = NSSegmentedControl(
        labels: [L10n.t("亮度", "Luma"), "RGB"],
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let histogramHeaderStack = NSStackView()
    private let histogramView = HistogramView()
    private let headroomView = HeadroomMeterView()
    private let statsStack = NSStackView()
    private let sdrToHDRControl = SDRToHDRControlView()
    private let rawEDRControl = RawEDRControlView()
    private let adjustmentsControl = ImageAdjustmentsControlView()
    private var sdrToHDRTopConstraint: NSLayoutConstraint!
    private var sdrToHDRHeightConstraint: NSLayoutConstraint!
    private var rawEDRTopConstraint: NSLayoutConstraint!
    private var rawEDRHeightConstraint: NSLayoutConstraint!
    private var collapsedSections: Set<String> = []

    var onSDRToHDRToggle: ((Bool) -> Void)?
    var onSDRToHDRStrength: ((Float) -> Void)?
    var onRawEDRChange: ((Float) -> Void)?
    var onImageAdjustmentsChange: ((ImageAdjustments) -> Void)?

    private var lastFileName: String?
    private var lastMetadata: ImageMetadata?
    private var lastFileURL: URL?
    /// 来自 `ImageItem` 的文件信息；有值时信息面板不再额外 stat 每个文件。
    private var lastFileSize: Int64?
    private var lastModificationDate: Date?

    override func loadView() {
        view = NSView()
        view.wantsLayer = true

        // Inspector 玻璃：与侧栏共用窗口底层的模糊图像。
        view.addSubview(glassView)

        headerLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        headerLabel.textColor = .secondaryLabelColor
        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerLabel)

        zoomLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        zoomLabel.textColor = .secondaryLabelColor
        zoomLabel.alignment = .right
        zoomLabel.lineBreakMode = .byTruncatingTail
        zoomLabel.isHidden = true
        zoomLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(zoomLabel)
        view.addSubview(copyButton)

        histogramTitleLabel.font = .systemFont(ofSize: 10.5, weight: .semibold)
        histogramTitleLabel.textColor = .secondaryLabelColor
        histogramTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        histogramTitleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        histogramModeControl.controlSize = .small
        histogramModeControl.segmentStyle = .rounded
        histogramModeControl.selectedSegment = ViewPreferences.histogramMode.rawValue
        histogramModeControl.target = self
        histogramModeControl.action = #selector(changeHistogramMode(_:))
        histogramModeControl.setWidth(40, forSegment: 0)
        histogramModeControl.setWidth(40, forSegment: 1)
        histogramModeControl.translatesAutoresizingMaskIntoConstraints = false
        histogramModeControl.setContentHuggingPriority(.required, for: .horizontal)

        histogramHeaderStack.orientation = .horizontal
        histogramHeaderStack.alignment = .centerY
        histogramHeaderStack.distribution = .fill
        histogramHeaderStack.spacing = 8
        histogramHeaderStack.translatesAutoresizingMaskIntoConstraints = false
        histogramHeaderStack.addArrangedSubview(histogramTitleLabel)
        histogramHeaderStack.addArrangedSubview(histogramModeControl)

        histogramView.translatesAutoresizingMaskIntoConstraints = false
        histogramView.mode = ViewPreferences.histogramMode == .rgb ? .rgb : .luminance
        headroomView.translatesAutoresizingMaskIntoConstraints = false
        headroomView.isHidden = true

        statsStack.orientation = .vertical
        statsStack.alignment = .leading
        statsStack.distribution = .fill
        statsStack.spacing = 6
        statsStack.detachesHiddenViews = true
        statsStack.translatesAutoresizingMaskIntoConstraints = false
        statsStack.addArrangedSubview(histogramHeaderStack)
        statsStack.addArrangedSubview(histogramView)
        statsStack.addArrangedSubview(headroomView)
        view.addSubview(statsStack)

        sdrToHDRControl.translatesAutoresizingMaskIntoConstraints = false
        sdrToHDRControl.onToggle = { [weak self] enabled in
            self?.onSDRToHDRToggle?(enabled)
        }
        sdrToHDRControl.onStrengthChanged = { [weak self] strength in
            self?.onSDRToHDRStrength?(strength)
        }
        view.addSubview(sdrToHDRControl)

        rawEDRControl.translatesAutoresizingMaskIntoConstraints = false
        rawEDRControl.onChange = { [weak self] amount in
            self?.onRawEDRChange?(amount)
        }
        view.addSubview(rawEDRControl)

        adjustmentsControl.translatesAutoresizingMaskIntoConstraints = false
        adjustmentsControl.onChange = { [weak self] adjustments in
            self?.onImageAdjustmentsChange?(adjustments)
        }
        view.addSubview(adjustmentsControl)

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.distribution = .fill
        contentStack.spacing = 3
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        rawEDRTopConstraint = rawEDRControl.topAnchor.constraint(
            equalTo: statsStack.bottomAnchor,
            constant: 0
        )
        rawEDRHeightConstraint = rawEDRControl.heightAnchor.constraint(equalToConstant: 0)
        rawEDRControl.isHidden = true

        sdrToHDRTopConstraint = sdrToHDRControl.topAnchor.constraint(
            equalTo: rawEDRControl.bottomAnchor,
            constant: 8
        )
        sdrToHDRHeightConstraint = sdrToHDRControl.heightAnchor.constraint(equalToConstant: 76)

        documentView.addSubview(contentStack)
        documentView.translatesAutoresizingMaskIntoConstraints = false

        scrollView.documentView = documentView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        NSLayoutConstraint.activate([
            glassView.topAnchor.constraint(equalTo: view.topAnchor),
            glassView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            glassView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            glassView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            headerLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            headerLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),

            zoomLabel.trailingAnchor.constraint(equalTo: copyButton.leadingAnchor, constant: -8),
            zoomLabel.leadingAnchor.constraint(greaterThanOrEqualTo: headerLabel.trailingAnchor, constant: 8),
            zoomLabel.centerYAnchor.constraint(equalTo: headerLabel.centerYAnchor),

            copyButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            copyButton.centerYAnchor.constraint(equalTo: headerLabel.centerYAnchor),
            copyButton.widthAnchor.constraint(equalToConstant: 18),
            copyButton.heightAnchor.constraint(equalToConstant: 18),

            statsStack.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 8),
            statsStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            statsStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),

            histogramView.widthAnchor.constraint(equalTo: statsStack.widthAnchor),
            histogramView.heightAnchor.constraint(equalToConstant: 110),
            histogramHeaderStack.widthAnchor.constraint(equalTo: statsStack.widthAnchor),
            histogramHeaderStack.heightAnchor.constraint(equalToConstant: 20),
            headroomView.widthAnchor.constraint(equalTo: statsStack.widthAnchor),
            headroomView.heightAnchor.constraint(equalToConstant: 76),

            sdrToHDRTopConstraint,
            sdrToHDRControl.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            sdrToHDRControl.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            sdrToHDRHeightConstraint,

            rawEDRTopConstraint,
            rawEDRControl.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            rawEDRControl.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            rawEDRHeightConstraint,

            adjustmentsControl.topAnchor.constraint(equalTo: sdrToHDRControl.bottomAnchor, constant: 4),
            adjustmentsControl.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            adjustmentsControl.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),

            scrollView.topAnchor.constraint(equalTo: adjustmentsControl.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            documentView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            documentView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),

            contentStack.topAnchor.constraint(equalTo: documentView.topAnchor, constant: 4),
            contentStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor, constant: 14),
            contentStack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor, constant: -14),
            contentStack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor, constant: -14)
        ])

        rebuild()
    }

    // MARK: - 数据入口

    func update(
        fileName: String?,
        metadata: ImageMetadata?,
        fileURL: URL? = nil,
        fileSize: Int64? = nil,
        modificationDate: Date? = nil
    ) {
        lastFileName = fileName
        lastMetadata = metadata
        lastFileURL = fileURL
        lastFileSize = fileSize
        lastModificationDate = modificationDate
        rebuild()
    }

    /// 文件被改名或移动时只换名称，不重新解码。
    func updateFileName(_ fileName: String, fileURL: URL? = nil) {
        lastFileName = fileName
        if let fileURL {
            lastFileURL = fileURL
        }
        rebuild()
    }

    func clear() {
        lastFileName = nil
        lastMetadata = nil
        lastFileURL = nil
        lastFileSize = nil
        lastModificationDate = nil
        rebuild()
    }

    /// RAW 才有 EDR 滑杆；其他格式隐藏。`isRaw` 由调用方按扩展名判断。
    func updateRawEDR(isRaw: Bool, amount: Float, measuredHeadroom: Float?) {
        let hidden = !isRaw
        rawEDRControl.isHidden = hidden
        rawEDRTopConstraint.constant = hidden ? 0 : 8
        rawEDRHeightConstraint.constant = hidden ? 0 : 66
        guard !hidden else { return }
        rawEDRControl.update(amount: amount, measuredHeadroom: measuredHeadroom)
    }

    // MARK: - 图像统计

    @objc private func changeHistogramMode(_ sender: NSSegmentedControl) {
        let mode: ViewPreferences.HistogramMode = sender.selectedSegment == 1 ? .rgb : .luminance
        ViewPreferences.histogramMode = mode
        histogramView.mode = mode == .rgb ? .rgb : .luminance
    }

    func updateStats(histogram: ImageHistogram?, headroom: HeadroomStats?) {
        histogramView.histogram = histogram
        headroomView.stats = headroom
        headroomView.isHidden = headroom == nil
    }

    func updateZoom(percent: Int, visible: Bool) {
        zoomLabel.stringValue = L10n.t("缩放 \(percent)%", "Zoom \(percent)%")
        zoomLabel.isHidden = !visible
        zoomLabel.setAccessibilityLabel(zoomLabel.stringValue)
    }

    func updateSDRToHDR(
        available: Bool,
        isHDRSource: Bool,
        enabled: Bool,
        strength: Float,
        status: String?
    ) {
        setSDRToHDRVisible(!isHDRSource)
        sdrToHDRControl.setAvailable(available)
        sdrToHDRControl.setToggle(enabled)
        sdrToHDRControl.setStrength(strength)
        sdrToHDRControl.setStatus(status)
    }

    private func setSDRToHDRVisible(_ visible: Bool) {
        let hidden = !visible
        guard sdrToHDRControl.isHidden != hidden else { return }
        sdrToHDRControl.isHidden = hidden
        sdrToHDRTopConstraint.constant = hidden ? 0 : 8
        sdrToHDRHeightConstraint.constant = hidden ? 0 : 76
    }

    func updateAdjustments(_ adjustments: ImageAdjustments) {
        adjustmentsControl.setAdjustments(adjustments)
    }

    #if DEBUG
    /// 调试用：把信息面板滚到底部，检查新增的拍摄行是否可达。
    func debugCopyAll() {
        copyAll()
    }

    func debugScrollToBottom() {
        let clip = scrollView.contentView
        let maxY = max(0, documentView.frame.height - clip.bounds.height)
        clip.scroll(to: NSPoint(x: 0, y: maxY))
        scrollView.reflectScrolledClipView(clip)
    }

    func debugToggleSection(_ title: String) {
        if collapsedSections.contains(title) {
            collapsedSections.remove(title)
        } else {
            collapsedSections.insert(title)
        }
        rebuild()
    }

    /// 调试用：切换直方图模式；不写 ViewPreferences（不持久化），
    /// 避免 `--ui-script` 验收运行污染真实偏好。
    func debugSetHistogramMode(_ rgb: Bool) {
        let mode: ViewPreferences.HistogramMode = rgb ? .rgb : .luminance
        histogramModeControl.selectedSegment = rgb ? 1 : 0
        histogramView.mode = mode == .rgb ? .rgb : .luminance
    }
    #endif

    // MARK: - 复制

    @objc private func copyAll() {
        let sections = MetadataSummary.sections(
            fileName: lastFileName,
            metadata: lastMetadata,
            fileURL: lastFileURL,
            fileSize: lastFileSize,
            modificationDate: lastModificationDate
        )
        guard !sections.isEmpty else { return }
        var lines: [String] = []
        for section in sections {
            lines.append(section.title)
            lines.append(contentsOf: section.rows.map { "\($0.label): \($0.value)" })
            lines.append("")
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines),
                                       forType: .string)
    }

    // MARK: - 渲染

    private func rebuild() {
        for arranged in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
        }

        let sections = MetadataSummary.sections(
            fileName: lastFileName,
            metadata: lastMetadata,
            fileURL: lastFileURL,
            fileSize: lastFileSize,
            modificationDate: lastModificationDate
        )
        let hasContent = !sections.isEmpty
        scrollView.isHidden = !hasContent
        copyButton.isEnabled = hasContent

        for section in sections {
            let sectionView = MetadataSectionView(
                title: section.title,
                rows: section.rows,
                collapsed: collapsedSections.contains(section.title)
            )
            sectionView.onToggle = { [weak self] collapsed in
                guard let self else { return }
                if collapsed {
                    self.collapsedSections.insert(section.title)
                } else {
                    self.collapsedSections.remove(section.title)
                }
            }
            contentStack.addArrangedSubview(sectionView)
            sectionView.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
            contentStack.setCustomSpacing(10, after: sectionView)
        }
    }
}

/// 面板底部需要一个从顶部开始排布的滚动内容视图。
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// 一行「标签 + 值」；值过长时中间截断，悬停看全文，可选中复制。
private final class MetadataRowView: NSView {
    private static let labelWidth: CGFloat = 76
    private let label: String
    private let value: String

    init(label: String, value: String) {
        self.label = label
        self.value = value
        super.init(frame: .zero)

        let menu = NSMenu()
        let copyValue = NSMenuItem(title: L10n.t("复制值", "Copy value"), action: #selector(copyValue), keyEquivalent: "")
        copyValue.target = self
        menu.addItem(copyValue)
        let copyLine = NSMenuItem(title: L10n.t("复制整行", "Copy row"), action: #selector(copyLine), keyEquivalent: "")
        copyLine.target = self
        menu.addItem(copyLine)
        self.menu = menu

        let labelField = NSTextField(labelWithString: label)
        labelField.font = .systemFont(ofSize: 11)
        labelField.textColor = .secondaryLabelColor
        labelField.setContentHuggingPriority(.required, for: .horizontal)
        labelField.setContentCompressionResistancePriority(.required, for: .horizontal)
        labelField.translatesAutoresizingMaskIntoConstraints = false

        let valueField = NSTextField(labelWithString: value)
        valueField.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        valueField.textColor = .labelColor
        valueField.lineBreakMode = .byTruncatingMiddle
        valueField.usesSingleLineMode = true
        valueField.isSelectable = true
        valueField.menu = menu
        valueField.toolTip = value
        valueField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        valueField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        valueField.translatesAutoresizingMaskIntoConstraints = false

        addSubview(labelField)
        addSubview(valueField)

        NSLayoutConstraint.activate([
            labelField.leadingAnchor.constraint(equalTo: leadingAnchor),
            labelField.topAnchor.constraint(equalTo: topAnchor),
            labelField.widthAnchor.constraint(equalToConstant: Self.labelWidth),

            valueField.leadingAnchor.constraint(equalTo: labelField.trailingAnchor, constant: 8),
            valueField.trailingAnchor.constraint(equalTo: trailingAnchor),
            valueField.topAnchor.constraint(equalTo: topAnchor),
            valueField.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @objc private func copyValue() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    @objc private func copyLine() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("\(label): \(value)", forType: .string)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }
}

/// 可折叠的元数据分组：标题行 + 若干参数行。
private final class MetadataSectionView: NSView {
    private let title: String
    private let headerButton = NSButton()
    private let rowsStack = NSStackView()
    private let sectionStack = NSStackView()
    private var collapsed: Bool
    var onToggle: ((Bool) -> Void)?

    init(title: String, rows: [MetadataRow], collapsed: Bool) {
        self.title = title
        self.collapsed = collapsed
        super.init(frame: .zero)

        headerButton.isBordered = false
        headerButton.bezelStyle = .inline
        headerButton.alignment = .left
        headerButton.imagePosition = .imageLeading
        headerButton.contentTintColor = .tertiaryLabelColor
        headerButton.target = self
        headerButton.action = #selector(toggleCollapsed(_:))
        headerButton.translatesAutoresizingMaskIntoConstraints = false

        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.distribution = .fill
        rowsStack.spacing = 3
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        for row in rows {
            let rowView = MetadataRowView(label: row.label, value: row.value)
            rowsStack.addArrangedSubview(rowView)
            rowView.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
        }

        sectionStack.orientation = .vertical
        sectionStack.alignment = .leading
        sectionStack.distribution = .fill
        sectionStack.spacing = 2
        sectionStack.detachesHiddenViews = true
        sectionStack.translatesAutoresizingMaskIntoConstraints = false
        sectionStack.addArrangedSubview(headerButton)
        sectionStack.addArrangedSubview(rowsStack)
        addSubview(sectionStack)

        NSLayoutConstraint.activate([
            sectionStack.topAnchor.constraint(equalTo: topAnchor),
            sectionStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            sectionStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            sectionStack.bottomAnchor.constraint(equalTo: bottomAnchor),

            headerButton.widthAnchor.constraint(equalTo: sectionStack.widthAnchor),
            headerButton.heightAnchor.constraint(equalToConstant: 18),
            rowsStack.widthAnchor.constraint(equalTo: sectionStack.widthAnchor)
        ])

        updateHeader()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    @objc private func toggleCollapsed(_ sender: Any?) {
        collapsed.toggle()
        updateHeader()
        onToggle?(collapsed)
    }

    private func updateHeader() {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        headerButton.attributedTitle = NSAttributedString(string: title, attributes: attributes)

        let symbol = NSImage(
            systemSymbolName: collapsed ? "chevron.right" : "chevron.down",
            accessibilityDescription: collapsed ? L10n.t("展开", "Expand") : L10n.t("收起", "Collapse")
        )
        headerButton.image = symbol?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        )
        headerButton.contentTintColor = .tertiaryLabelColor
        rowsStack.isHidden = collapsed
    }
}
