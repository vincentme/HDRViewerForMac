import AppKit

/// Inspector 里的 SDR→HDR 开关与强度滑杆。推理只发生一次，滑杆仅更新 shader。
final class SDRToHDRControlView: NSView {
    var onToggle: ((Bool) -> Void)?
    var onStrengthChanged: ((Float) -> Void)?

    private let titleButton = NSButton(
        checkboxWithTitle: "SDR→HDR",
        target: nil,
        action: nil
    )
    private let statusLabel = NSTextField(labelWithString: "")
    private let strengthLabel = NSTextField(labelWithString: "")
    private let slider = NSSlider(value: 1, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let lowLabel = NSTextField(labelWithString: "0")
    private let highLabel = NSTextField(labelWithString: "100%")
    private var updating = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        titleButton.font = .systemFont(ofSize: 11, weight: .semibold)
        titleButton.target = self
        titleButton.action = #selector(toggleChanged)
        titleButton.translatesAutoresizingMaskIntoConstraints = false
        titleButton.toolTip = L10n.t(
            "用 GMNet 为 SDR 图片生成 HDR 高光",
            "Use GMNet to generate HDR highlights for an SDR image"
        )
        titleButton.setAccessibilityLabel(L10n.t("SDR 转 HDR 开关", "SDR to HDR toggle"))

        statusLabel.font = .systemFont(ofSize: 10)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.alignment = .right
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        strengthLabel.font = .systemFont(ofSize: 10)
        strengthLabel.textColor = .secondaryLabelColor
        strengthLabel.translatesAutoresizingMaskIntoConstraints = false

        slider.target = self
        slider.action = #selector(strengthChanged)
        slider.isContinuous = true
        slider.numberOfTickMarks = 11
        slider.allowsTickMarkValuesOnly = true
        slider.tickMarkPosition = .below
        slider.setAccessibilityLabel(L10n.t("SDR 转 HDR 强度", "SDR to HDR strength"))
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.toolTip = L10n.t("调节 GMNet 高光强度（10% 一档）", "Adjust GMNet strength in 10% steps")

        for label in [lowLabel, highLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: 9, weight: .regular)
            label.textColor = .tertiaryLabelColor
            label.translatesAutoresizingMaskIntoConstraints = false
        }
        highLabel.alignment = .right

        addSubview(titleButton)
        addSubview(statusLabel)
        addSubview(strengthLabel)
        addSubview(slider)
        addSubview(lowLabel)
        addSubview(highLabel)

        NSLayoutConstraint.activate([
            titleButton.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleButton.topAnchor.constraint(equalTo: topAnchor),

            statusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleButton.trailingAnchor, constant: 8),
            statusLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: titleButton.centerYAnchor),

            strengthLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            strengthLabel.topAnchor.constraint(equalTo: titleButton.bottomAnchor, constant: 7),

            slider.leadingAnchor.constraint(equalTo: strengthLabel.trailingAnchor, constant: 8),
            slider.trailingAnchor.constraint(equalTo: trailingAnchor),
            slider.centerYAnchor.constraint(equalTo: strengthLabel.centerYAnchor),

            lowLabel.leadingAnchor.constraint(equalTo: slider.leadingAnchor),
            lowLabel.topAnchor.constraint(equalTo: slider.bottomAnchor, constant: 1),
            highLabel.trailingAnchor.constraint(equalTo: slider.trailingAnchor),
            highLabel.topAnchor.constraint(equalTo: lowLabel.topAnchor)
        ])

        setAvailable(false)
        setStrength(ViewPreferences.sdrToHDRStrength)
        setStatus(nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    func setAvailable(_ available: Bool) {
        titleButton.isEnabled = available
        slider.isEnabled = available && titleButton.state == .on
        titleButton.toolTip = available
            ? L10n.t("用 GMNet 为 SDR 图片生成 HDR 高光", "Use GMNet to generate HDR highlights for an SDR image")
            : L10n.t("当前图片不支持 SDR→HDR", "SDR→HDR is not available for this image")
    }

    func setToggle(_ enabled: Bool) {
        updating = true
        titleButton.state = enabled ? .on : .off
        updating = false
        slider.isEnabled = titleButton.isEnabled && enabled
    }

    func setStrength(_ strength: Float) {
        let value = Double(ViewPreferences.quantizedSDRToHDRStrength(strength))
        updating = true
        slider.doubleValue = value
        strengthLabel.stringValue = L10n.t(
            "强度 \(Int((value * 100).rounded()))%",
            "Strength \(Int((value * 100).rounded()))%"
        )
        updating = false
    }

    func setStatus(_ status: String?) {
        statusLabel.stringValue = status ?? ""
        statusLabel.isHidden = status == nil || status?.isEmpty == true
    }

    @objc private func toggleChanged() {
        guard !updating else { return }
        let enabled = titleButton.state == .on
        slider.isEnabled = titleButton.isEnabled && enabled
        onToggle?(enabled)
    }

    @objc private func strengthChanged() {
        guard !updating else { return }
        let value = ViewPreferences.quantizedSDRToHDRStrength(Float(slider.doubleValue))
        setStrength(value)
        onStrengthChanged?(value)
    }
}
