import AppKit

/// Inspector 的基础图像调整：曝光 / 暗部 / 高光。实时更新 shader，保存时复用。
final class ImageAdjustmentsControlView: NSView {
    var onChange: ((ImageAdjustments) -> Void)?

    private let titleLabel = NSTextField(labelWithString: L10n.t("调整", "Adjust"))
    private let resetButton = NSButton(title: L10n.t("重置", "Reset"), target: nil, action: nil)
    private let exposureSlider = NSSlider(value: 0, minValue: -3, maxValue: 3, target: nil, action: nil)
    private let shadowsSlider = NSSlider(value: 0, minValue: -1, maxValue: 1, target: nil, action: nil)
    private let highlightsSlider = NSSlider(value: 0, minValue: -1, maxValue: 1, target: nil, action: nil)
    private let exposureValue = NSTextField(labelWithString: "0.0 EV")
    private let shadowsValue = NSTextField(labelWithString: "0%")
    private let highlightsValue = NSTextField(labelWithString: "0%")
    private var updating = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        titleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        resetButton.isBordered = false
        resetButton.bezelStyle = .inline
        resetButton.font = .systemFont(ofSize: 10)
        resetButton.contentTintColor = .linkColor
        resetButton.target = self
        resetButton.action = #selector(reset)
        resetButton.translatesAutoresizingMaskIntoConstraints = false

        for slider in [exposureSlider, shadowsSlider, highlightsSlider] {
            slider.isContinuous = true
            slider.target = self
            slider.action = #selector(sliderChanged)
            slider.translatesAutoresizingMaskIntoConstraints = false
        }

        for field in [exposureValue, shadowsValue, highlightsValue] {
            field.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
            field.textColor = .secondaryLabelColor
            field.alignment = .right
            field.translatesAutoresizingMaskIntoConstraints = false
        }

        let exposureRow = makeRow(
            title: L10n.t("曝光", "Exposure"),
            slider: exposureSlider,
            value: exposureValue
        )
        let shadowsRow = makeRow(
            title: L10n.t("暗部", "Shadows"),
            slider: shadowsSlider,
            value: shadowsValue
        )
        let highlightsRow = makeRow(
            title: L10n.t("高光", "Highlights"),
            slider: highlightsSlider,
            value: highlightsValue
        )

        addSubview(titleLabel)
        addSubview(resetButton)
        addSubview(exposureRow)
        addSubview(shadowsRow)
        addSubview(highlightsRow)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleLabel.topAnchor.constraint(equalTo: topAnchor),
            resetButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            resetButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),

            exposureRow.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 5),
            exposureRow.leadingAnchor.constraint(equalTo: leadingAnchor),
            exposureRow.trailingAnchor.constraint(equalTo: trailingAnchor),

            shadowsRow.topAnchor.constraint(equalTo: exposureRow.bottomAnchor, constant: 2),
            shadowsRow.leadingAnchor.constraint(equalTo: leadingAnchor),
            shadowsRow.trailingAnchor.constraint(equalTo: trailingAnchor),

            highlightsRow.topAnchor.constraint(equalTo: shadowsRow.bottomAnchor, constant: 2),
            highlightsRow.leadingAnchor.constraint(equalTo: leadingAnchor),
            highlightsRow.trailingAnchor.constraint(equalTo: trailingAnchor),
            highlightsRow.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        reset()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    func setAdjustments(_ adjustments: ImageAdjustments) {
        let value = adjustments.clamped()
        updating = true
        exposureSlider.doubleValue = Double(value.exposure)
        shadowsSlider.doubleValue = Double(value.shadows)
        highlightsSlider.doubleValue = Double(value.highlights)
        updateLabels(value)
        updating = false
    }

    @objc private func sliderChanged() {
        guard !updating else { return }
        let value = currentValue()
        updateLabels(value)
        onChange?(value)
    }

    @objc private func reset() {
        updating = true
        exposureSlider.doubleValue = 0
        shadowsSlider.doubleValue = 0
        highlightsSlider.doubleValue = 0
        updating = false
        setAdjustments(.identity)
        onChange?(.identity)
    }

    private func currentValue() -> ImageAdjustments {
        ImageAdjustments(
            exposure: Float(exposureSlider.doubleValue),
            shadows: Float(shadowsSlider.doubleValue),
            highlights: Float(highlightsSlider.doubleValue)
        ).clamped()
    }

    private func updateLabels(_ value: ImageAdjustments) {
        exposureValue.stringValue = String(format: "%+.1f EV", value.exposure)
        shadowsValue.stringValue = "\(Int((value.shadows * 100).rounded()))%"
        highlightsValue.stringValue = "\(Int((value.highlights * 100).rounded()))%"
    }

    private func makeRow(title: String, slider: NSSlider, value: NSTextField) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 10)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false

        row.addSubview(label)
        row.addSubview(slider)
        row.addSubview(value)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            label.widthAnchor.constraint(equalToConstant: 44),

            slider.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 5),
            slider.trailingAnchor.constraint(equalTo: value.leadingAnchor, constant: -5),
            slider.centerYAnchor.constraint(equalTo: row.centerYAnchor),

            value.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            value.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            value.widthAnchor.constraint(equalToConstant: 48),

            row.heightAnchor.constraint(equalToConstant: 19)
        ])
        return row
    }
}
