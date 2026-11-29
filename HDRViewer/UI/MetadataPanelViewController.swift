import AppKit

/// 侧边栏下半部分：当前图像的文件与图像参数。
///
/// 第 1 期先接上已有的 `ImageMetadata`（尺寸、位深、色彩空间、headroom、帧数与方向），
/// EXIF 采集信息在第 3 期由 `MetadataSummary` 追加一组，面板本身不需要改结构。
final class MetadataPanelViewController: NSViewController {
    /// 点击折叠箭头时通知外层改高度。
    var onToggleCollapse: (() -> Void)?

    private let backgroundView = NSVisualEffectView()
    private let headerLabel = NSTextField(labelWithString: "信息")
    private lazy var collapseButton: NSButton = {
        let button = NSButton()
        button.isBordered = false
        button.bezelStyle = .inline
        button.imagePosition = .imageOnly
        button.contentTintColor = .secondaryLabelColor
        button.target = self
        button.action = #selector(toggleCollapse(_:))
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()
    private lazy var copyButton: NSButton = {
        let button = NSButton(title: "复制", target: self, action: #selector(copyAll))
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = .systemFont(ofSize: 10.5)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.toolTip = "复制全部信息"
        return button
    }()
    private let scrollView = NSScrollView()
    private let documentView = FlippedView()
    private let contentStack = NSStackView()
    private let emptyLabel = NSTextField(labelWithString: "选择一张图像查看参数")

    private var lastFileName: String?
    private var lastMetadata: ImageMetadata?

    override func loadView() {
        view = NSView()

        backgroundView.material = .sidebar
        backgroundView.blendingMode = .behindWindow
        backgroundView.state = .followsWindowActiveState
        backgroundView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(backgroundView)

        headerLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        headerLabel.textColor = .labelColor
        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerLabel)
        view.addSubview(copyButton)
        view.addSubview(collapseButton)
        updateCollapseButton(collapsed: false)

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.distribution = .fill
        contentStack.spacing = 5
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        documentView.addSubview(contentStack)
        documentView.translatesAutoresizingMaskIntoConstraints = false

        scrollView.documentView = documentView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        emptyLabel.font = .systemFont(ofSize: 11.5)
        emptyLabel.textColor = .tertiaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            backgroundView.topAnchor.constraint(equalTo: view.topAnchor),
            backgroundView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backgroundView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            backgroundView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            headerLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            headerLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            copyButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -36),
            copyButton.topAnchor.constraint(equalTo: view.topAnchor, constant: 4),
            collapseButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            collapseButton.centerYAnchor.constraint(equalTo: copyButton.centerYAnchor),
            collapseButton.widthAnchor.constraint(equalToConstant: 18),
            collapseButton.heightAnchor.constraint(equalToConstant: 18),

            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            documentView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            documentView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),

            contentStack.topAnchor.constraint(equalTo: documentView.topAnchor, constant: 4),
            contentStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor, constant: 14),
            contentStack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor, constant: -14),
            contentStack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor, constant: -14),

            emptyLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16)
        ])

        // 面板隐藏时高度为 0，scrollView 的「顶部偏移 + 底部贴合」无法同时满足；
        // 顶部约束降到 defaultHigh，允许被断开。
        let scrollTop = scrollView.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 6)
        scrollTop.priority = .defaultHigh
        scrollTop.isActive = true

        rebuild()
    }

    // MARK: - 数据入口

    func update(fileName: String?, metadata: ImageMetadata?) {
        lastFileName = fileName
        lastMetadata = metadata
        rebuild()
    }

    /// 文件被改名或移动时只换名称，不重新解码。
    func updateFileName(_ fileName: String) {
        lastFileName = fileName
        rebuild()
    }

    func clear() {
        lastFileName = nil
        lastMetadata = nil
        rebuild()
    }

    /// 折叠时只留标题栏，隐藏内容与复制按钮。
    func setCollapsed(_ collapsed: Bool) {
        scrollView.isHidden = collapsed
        emptyLabel.isHidden = collapsed
        copyButton.isHidden = collapsed
        updateCollapseButton(collapsed: collapsed)
    }

    @objc private func toggleCollapse(_ sender: Any?) {
        onToggleCollapse?()
    }

    private func updateCollapseButton(collapsed: Bool) {
        let name = collapsed ? "chevron.up" : "chevron.down"
        collapseButton.image = NSImage(
            systemSymbolName: name,
            accessibilityDescription: collapsed ? "展开信息面板" : "收起信息面板"
        )
        collapseButton.toolTip = collapsed ? "展开信息面板" : "收起信息面板"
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
    #endif

    // MARK: - 复制

    @objc private func copyAll() {
        let sections = MetadataSummary.sections(fileName: lastFileName, metadata: lastMetadata)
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

        let sections = MetadataSummary.sections(fileName: lastFileName, metadata: lastMetadata)
        let hasContent = !sections.isEmpty
        scrollView.isHidden = !hasContent
        emptyLabel.isHidden = hasContent

        for (sectionIndex, section) in sections.enumerated() {
            let title = NSTextField(labelWithString: section.title)
            title.font = .systemFont(ofSize: 11, weight: .medium)
            title.textColor = .secondaryLabelColor
            contentStack.addArrangedSubview(title)
            title.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
            contentStack.setCustomSpacing(4, after: title)

            for row in section.rows {
                let rowView = MetadataRowView(label: row.label, value: row.value)
                contentStack.addArrangedSubview(rowView)
                rowView.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
            }

            if sectionIndex < sections.count - 1 {
                if let last = contentStack.arrangedSubviews.last {
                    contentStack.setCustomSpacing(14, after: last)
                }
            }
        }
    }
}

/// 面板底部需要一个从顶部开始排布的滚动内容视图。
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// 一行「标签 + 值」；值过长时中间截断，悬停看全文，可选中复制。
private final class MetadataRowView: NSView {
    private static let labelWidth: CGFloat = 58
    private let label: String
    private let value: String

    init(label: String, value: String) {
        self.label = label
        self.value = value
        super.init(frame: .zero)

        let menu = NSMenu()
        let copyValue = NSMenuItem(title: "复制值", action: #selector(copyValue), keyEquivalent: "")
        copyValue.target = self
        menu.addItem(copyValue)
        let copyLine = NSMenuItem(title: "复制整行", action: #selector(copyLine), keyEquivalent: "")
        copyLine.target = self
        menu.addItem(copyLine)
        self.menu = menu

        let labelField = NSTextField(labelWithString: label)
        labelField.font = .systemFont(ofSize: 11.5)
        labelField.textColor = .secondaryLabelColor
        labelField.setContentHuggingPriority(.required, for: .horizontal)
        labelField.setContentCompressionResistancePriority(.required, for: .horizontal)
        labelField.translatesAutoresizingMaskIntoConstraints = false

        let valueField = NSTextField(labelWithString: value)
        valueField.font = .systemFont(ofSize: 11.5)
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
