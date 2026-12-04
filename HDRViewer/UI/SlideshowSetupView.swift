import AppKit

/// 开始幻灯片前弹出的参数面板；读取并写回跨会话的 SlideshowPreferences。
final class SlideshowSetupView: NSView {
    private let orderControl = NSSegmentedControl(
        labels: [L10n.t("顺序", "Sequential"), L10n.t("随机", "Shuffle")],
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let subfoldersCheckbox = NSButton(
        checkboxWithTitle: L10n.t("包含子文件夹", "Include Subfolders"),
        target: nil,
        action: nil
    )
    private let immersiveCheckbox = NSButton(
        checkboxWithTitle: L10n.t("沉浸模式（禅模式 + 全屏）", "Immersive (Zen + Full Screen)"),
        target: nil,
        action: nil
    )
    private let intervalField = NSTextField(string: "")
    private let intervalStepper = NSStepper()
    private let transitionPopup = NSPopUpButton()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        buildUI()
        loadPreferences()
    }

    required init?(coder: NSCoder) {
        nil
    }

    var interval: TimeInterval {
        let value = Double(intervalField.stringValue)
            ?? SlideshowPreferences.interval
        return min(max(value, 1), 120)
    }

    func applyToPreferences() {
        SlideshowPreferences.shuffle = orderControl.selectedSegment == 1
        SlideshowPreferences.includeSubfolders = subfoldersCheckbox.state == .on
        SlideshowPreferences.immersive = immersiveCheckbox.state == .on
        SlideshowPreferences.interval = interval
        if let selected = transitionPopup.selectedItem,
           let transition = SlideshowTransition(rawValue: selected.tag) {
            SlideshowPreferences.transition = transition
        }
    }

    private func loadPreferences() {
        orderControl.selectedSegment = SlideshowPreferences.shuffle ? 1 : 0
        subfoldersCheckbox.state = SlideshowPreferences.includeSubfolders ? .on : .off
        immersiveCheckbox.state = SlideshowPreferences.immersive ? .on : .off
        let seconds = Int(SlideshowPreferences.interval.rounded())
        intervalField.stringValue = "\(seconds)"
        intervalStepper.doubleValue = Double(seconds)
        transitionPopup.selectItem(withTag: SlideshowPreferences.transition.rawValue)
    }

    private func buildUI() {
        orderControl.segmentStyle = .rounded
        orderControl.controlSize = .regular

        intervalField.alignment = .right
        intervalField.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        intervalField.widthAnchor.constraint(equalToConstant: 56).isActive = true
        intervalField.target = self
        intervalField.action = #selector(intervalFieldChanged)
        let formatter = NumberFormatter()
        formatter.numberStyle = .none
        formatter.allowsFloats = false
        formatter.minimum = 1
        formatter.maximum = 120
        intervalField.formatter = formatter

        intervalStepper.minValue = 1
        intervalStepper.maxValue = 120
        intervalStepper.increment = 1
        intervalStepper.target = self
        intervalStepper.action = #selector(intervalStepperChanged)

        let intervalRow = NSStackView(views: [
            intervalField,
            NSTextField(labelWithString: L10n.t("秒", "s")),
            intervalStepper
        ])
        intervalRow.orientation = .horizontal
        intervalRow.spacing = 6
        intervalRow.alignment = .centerY

        for transition in SlideshowTransition.allCases {
            transitionPopup.addItem(withTitle: transition.title)
            transitionPopup.lastItem?.tag = transition.rawValue
        }
        transitionPopup.widthAnchor.constraint(equalToConstant: 160).isActive = true
        orderControl.widthAnchor.constraint(equalToConstant: 160).isActive = true

        let grid = NSGridView(views: [
            [label(L10n.t("播放顺序", "Order")), orderControl],
            [label(L10n.t("范围", "Scope")), subfoldersCheckbox],
            [label(L10n.t("显示", "Display")), immersiveCheckbox],
            [label(L10n.t("间隔", "Interval")), intervalRow],
            [label(L10n.t("过渡", "Transition")), transitionPopup]
        ])
        grid.rowSpacing = 12
        grid.columnSpacing = 14
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).xPlacement = .leading
        grid.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grid)

        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            grid.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            grid.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            grid.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        ])
    }

    private func label(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        label.alignment = .right
        return label
    }

    @objc private func intervalFieldChanged() {
        let value = min(max(Int(interval), 1), 120)
        intervalStepper.doubleValue = Double(value)
        intervalField.stringValue = "\(value)"
    }

    @objc private func intervalStepperChanged() {
        let value = min(max(Int(intervalStepper.doubleValue.rounded()), 1), 120)
        intervalStepper.doubleValue = Double(value)
        intervalField.stringValue = "\(value)"
    }
}
