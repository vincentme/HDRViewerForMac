import AppKit

/// Inspector 的基础图像调整：曝光 / 对比度 / 高光 / 阴影 / 白点 / 黑点。
/// 默认折叠；双击滑块重置单项，鼠标悬停在某行时可用 ↑/↓ 微调。
final class ImageAdjustmentsControlView: NSView {
    var onChange: ((ImageAdjustments) -> Void)?

    private static let headerHeight: CGFloat = 18
    private static let expandedHeight: CGFloat = 165

    private let headerButton = NSButton()
    private let resetButton = NSButton(title: L10n.t("重置", "Reset"), target: nil, action: nil)
    private let rowsStack = NSStackView()
    private var rows: [AdjustmentRow] = []
    private var expanded = false
    private var updating = false
    private var heightConstraint: NSLayoutConstraint!
    private var keyMonitor: Any?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false

        headerButton.isBordered = false
        headerButton.bezelStyle = .inline
        headerButton.alignment = .left
        headerButton.imagePosition = .imageLeading
        headerButton.target = self
        headerButton.action = #selector(toggleExpanded)
        headerButton.translatesAutoresizingMaskIntoConstraints = false
        headerButton.toolTip = L10n.t("展开调整", "Expand adjustments")

        resetButton.isBordered = false
        resetButton.bezelStyle = .inline
        resetButton.font = .systemFont(ofSize: 10)
        resetButton.contentTintColor = .linkColor
        resetButton.target = self
        resetButton.action = #selector(resetAll)
        resetButton.translatesAutoresizingMaskIntoConstraints = false

        rowsStack.orientation = .vertical
        rowsStack.alignment = .width
        rowsStack.distribution = .fill
        rowsStack.spacing = 2
        rowsStack.translatesAutoresizingMaskIntoConstraints = false

        let kinds: [AdjustmentRow.Kind] = [
            .exposure, .contrast, .highlights, .shadows, .whites, .blacks
        ]
        for kind in kinds {
            let row = AdjustmentRow(kind: kind)
            row.onValueChanged = { [weak self] in self?.rowValueChanged() }
            rows.append(row)
            rowsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
        }

        addSubview(headerButton)
        addSubview(resetButton)
        addSubview(rowsStack)

        heightConstraint = heightAnchor.constraint(equalToConstant: Self.headerHeight)
        NSLayoutConstraint.activate([
            heightConstraint,

            headerButton.topAnchor.constraint(equalTo: topAnchor),
            headerButton.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerButton.heightAnchor.constraint(equalToConstant: Self.headerHeight),
            headerButton.trailingAnchor.constraint(equalTo: resetButton.leadingAnchor, constant: -6),

            resetButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            resetButton.centerYAnchor.constraint(equalTo: headerButton.centerYAnchor),

            rowsStack.topAnchor.constraint(equalTo: headerButton.bottomAnchor, constant: 5),
            rowsStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            rowsStack.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])

        updateExpandedUI()
        installKeyMonitor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    deinit {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
    }

    func setAdjustments(_ adjustments: ImageAdjustments) {
        let value = adjustments.clamped()
        updating = true
        for row in rows {
            row.setValue(value[keyPath: row.kind.keyPath])
        }
        updating = false
    }

    @objc private func toggleExpanded() {
        expanded.toggle()
        updateExpandedUI()
    }

    @objc private func resetAll() {
        updating = true
        for row in rows {
            row.setValue(0)
        }
        updating = false
        onChange?(.identity)
    }

    private func updateExpandedUI() {
        rowsStack.isHidden = !expanded
        resetButton.isHidden = !expanded
        heightConstraint.constant = expanded ? Self.expandedHeight : Self.headerHeight
        headerButton.toolTip = expanded
            ? L10n.t("收起调整", "Collapse adjustments")
            : L10n.t("展开调整", "Expand adjustments")

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        headerButton.attributedTitle = NSAttributedString(
            string: "\(expanded ? "▾" : "▸") \(L10n.t("调整", "Adjust"))",
            attributes: attributes
        )
        headerButton.image = nil
        headerButton.contentTintColor = .tertiaryLabelColor
    }

    private func rowValueChanged() {
        guard !updating else { return }
        onChange?(currentValue())
    }

    private func currentValue() -> ImageAdjustments {
        var value = ImageAdjustments.identity
        for row in rows {
            value[keyPath: row.kind.keyPath] = row.value
        }
        return value.clamped()
    }

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  self.expanded,
                  let window = self.window,
                  window.isKeyWindow,
                  !self.isHiddenOrHasHiddenAncestor,
                  !(window.firstResponder is NSTextView)
            else { return event }

            let blocked: NSEvent.ModifierFlags = [.command, .control, .option]
            guard event.modifierFlags.intersection(blocked).isEmpty else { return event }
            guard event.keyCode == 126 || event.keyCode == 125 else { return event }

            let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
            let point = self.convert(windowPoint, from: nil)
            guard self.bounds.contains(point) else { return event }
            guard let row = self.rows.first(where: {
                $0.convert($0.bounds, to: self).contains(point)
            }) else { return event }

            row.adjust(
                by: event.keyCode == 126 ? 1 : -1,
                coarse: event.modifierFlags.contains(.shift)
            )
            return nil
        }
    }
}

private final class AdjustmentRow: NSView, NSTextFieldDelegate {
    enum Kind {
        case exposure, contrast, highlights, shadows, whites, blacks

        var title: String {
            switch self {
            case .exposure: return L10n.t("曝光", "Exposure")
            case .contrast: return L10n.t("对比度", "Contrast")
            case .highlights: return L10n.t("高光", "Highlights")
            case .shadows: return L10n.t("阴影", "Shadows")
            case .whites: return L10n.t("白点", "Whites")
            case .blacks: return L10n.t("黑点", "Blacks")
            }
        }

        var range: ClosedRange<Double> {
            self == .exposure ? -3...3 : -1...1
        }

        var keyPath: WritableKeyPath<ImageAdjustments, Float> {
            switch self {
            case .exposure: return \.exposure
            case .contrast: return \.contrast
            case .highlights: return \.highlights
            case .shadows: return \.shadows
            case .whites: return \.whites
            case .blacks: return \.blacks
            }
        }

        var step: Double {
            self == .exposure ? 0.1 : 0.01
        }

        var coarseStep: Double {
            self == .exposure ? 1.0 : 0.1
        }

        var isExposure: Bool { self == .exposure }
    }

    let kind: Kind
    var onValueChanged: (() -> Void)?
    private let slider: NSSlider
    private let valueContainer = NSView()
    private let numberField = NSTextField(string: "")
    private let unitLabel = NSTextField(labelWithString: "")
    private var invalidFeedbackWorkItem: DispatchWorkItem?

    init(kind: Kind) {
        self.kind = kind
        slider = NSSlider(
            value: 0,
            minValue: kind.range.lowerBound,
            maxValue: kind.range.upperBound,
            target: nil,
            action: nil
        )
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        toolTip = L10n.t(
            "双击左侧名称重置；右侧数值可直接输入；悬停时用 ↑/↓ 调整（Shift 加速）",
            "Double-click the name to reset; type the value; hover and use ↑/↓ to adjust (Shift for faster)"
        )

        let titleLabel = NSTextField(labelWithString: kind.title)
        titleLabel.font = .systemFont(ofSize: 10)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.isSelectable = false
        titleLabel.setAccessibilityLabel(kind.title)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        let resetClick = NSClickGestureRecognizer(target: self, action: #selector(resetFromTitle))
        resetClick.numberOfClicksRequired = 2
        titleLabel.addGestureRecognizer(resetClick)

        slider.isContinuous = true
        slider.setAccessibilityLabel(kind.title)
        slider.target = self
        slider.action = #selector(sliderChanged)
        slider.translatesAutoresizingMaskIntoConstraints = false

        numberField.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        numberField.textColor = .secondaryLabelColor
        numberField.alignment = .right
        numberField.isEditable = true
        numberField.isSelectable = true
        numberField.isBordered = false
        numberField.isBezeled = false
        numberField.drawsBackground = false
        numberField.focusRingType = .none
        numberField.usesSingleLineMode = true
        numberField.controlSize = .small
        numberField.delegate = self
        numberField.setAccessibilityLabel(L10n.t("\(kind.title)数值", "\(kind.title) value"))
        numberField.target = self
        numberField.action = #selector(commitValue)
        numberField.translatesAutoresizingMaskIntoConstraints = false

        unitLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        unitLabel.textColor = .secondaryLabelColor
        unitLabel.isSelectable = false
        unitLabel.isEditable = false
        unitLabel.translatesAutoresizingMaskIntoConstraints = false

        valueContainer.wantsLayer = true
        valueContainer.layer?.cornerRadius = 4
        valueContainer.layer?.masksToBounds = true
        valueContainer.translatesAutoresizingMaskIntoConstraints = false
        valueContainer.setAccessibilityElement(false)
        valueContainer.addSubview(numberField)
        valueContainer.addSubview(unitLabel)

        addSubview(titleLabel)
        addSubview(slider)
        addSubview(valueContainer)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleLabel.widthAnchor.constraint(equalToConstant: 54),
            titleLabel.firstBaselineAnchor.constraint(equalTo: numberField.firstBaselineAnchor),

            slider.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 6),
            slider.trailingAnchor.constraint(equalTo: valueContainer.leadingAnchor, constant: -6),
            slider.centerYAnchor.constraint(equalTo: centerYAnchor),

            valueContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            valueContainer.centerYAnchor.constraint(equalTo: centerYAnchor),
            valueContainer.widthAnchor.constraint(equalToConstant: 68),
            valueContainer.heightAnchor.constraint(equalToConstant: 20),

            numberField.leadingAnchor.constraint(equalTo: valueContainer.leadingAnchor, constant: 4),
            numberField.trailingAnchor.constraint(equalTo: unitLabel.leadingAnchor, constant: -2),
            numberField.centerYAnchor.constraint(equalTo: valueContainer.centerYAnchor),
            numberField.heightAnchor.constraint(equalToConstant: 18),

            unitLabel.trailingAnchor.constraint(equalTo: valueContainer.trailingAnchor, constant: -4),
            unitLabel.widthAnchor.constraint(equalToConstant: 16),
            unitLabel.firstBaselineAnchor.constraint(equalTo: numberField.firstBaselineAnchor),

            heightAnchor.constraint(equalToConstant: 22)
        ])
        setEditingAppearance(false)
        updateLabel()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    var value: Float { Float(slider.doubleValue) }

    func setValue(_ value: Float) {
        let clamped = min(max(Double(value), kind.range.lowerBound), kind.range.upperBound)
        slider.doubleValue = clamped
        updateLabel()
    }

    func adjust(by direction: Int, coarse: Bool) {
        let delta = (coarse ? kind.coarseStep : kind.step) * Double(direction)
        let next = min(max(slider.doubleValue + delta, kind.range.lowerBound), kind.range.upperBound)
        slider.doubleValue = next
        updateLabel()
        onValueChanged?()
    }

    @objc private func sliderChanged() {
        updateLabel()
        onValueChanged?()
    }

    @objc private func resetFromTitle() {
        let previous = slider.doubleValue
        setValue(0)
        if abs(previous) > 1e-6 {
            onValueChanged?()
        }
    }

    @objc private func commitValue() {
        let cleaned = numberField.stringValue
            .replacingOccurrences(of: "%", with: "")
            .replacingOccurrences(of: "EV", with: "")
            .replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let number = Double(cleaned) else {
            updateLabel()
            showInvalidInputFeedback()
            return
        }
        let previous = slider.doubleValue
        setValue(Float(kind.isExposure ? number : number / 100))
        if abs(slider.doubleValue - previous) > 1e-6 {
            onValueChanged?()
        } else {
            updateLabel()
        }
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        invalidFeedbackWorkItem?.cancel()
        invalidFeedbackWorkItem = nil
        setEditingAppearance(true)
        (numberField.currentEditor() as? NSTextView)?.selectAll(nil)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        setEditingAppearance(false)
        commitValue()
    }

    private func setEditingAppearance(_ editing: Bool) {
        let background = editing
            ? NSColor.textBackgroundColor.withAlphaComponent(0.62)
            : NSColor.textBackgroundColor.withAlphaComponent(0.16)
        valueContainer.layer?.backgroundColor = background.cgColor
        valueContainer.layer?.borderWidth = editing ? 1.5 : 1
        valueContainer.layer?.borderColor = editing
            ? NSColor.keyboardFocusIndicatorColor.withAlphaComponent(0.95).cgColor
            : NSColor.separatorColor.withAlphaComponent(0.55).cgColor
        numberField.textColor = editing ? .labelColor : .secondaryLabelColor
    }

    private func showInvalidInputFeedback() {
        NSSound.beep()
        valueContainer.layer?.backgroundColor = NSColor.systemRed
            .withAlphaComponent(0.16)
            .cgColor
        valueContainer.layer?.borderWidth = 1
        valueContainer.layer?.borderColor = NSColor.systemRed.cgColor

        invalidFeedbackWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.setEditingAppearance(false)
        }
        invalidFeedbackWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    private func updateLabel() {
        if kind.isExposure {
            numberField.stringValue = String(format: "%+.1f", slider.doubleValue)
            unitLabel.stringValue = "EV"
        } else {
            numberField.stringValue = "\(Int((slider.doubleValue * 100).rounded()))"
            unitLabel.stringValue = "%"
        }
    }
}
