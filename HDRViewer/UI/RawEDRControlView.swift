import AppKit

/// Inspector 里的 RAW 高光余量：直接控制 `CIRAWFilter.extendedDynamicRangeAmount`。
///
/// 与「内容 headroom 数值」不同，这个参数会真正改变解码输出的高光范围，
/// 所以每次改动都需要重新解码当前图（由上层做去抖）。
final class RawEDRControlView: NSView {
    var onChange: ((Float) -> Void)?

    private let titleLabel = NSTextField(labelWithString: L10n.t("RAW 高光余量", "RAW headroom"))
    private let statusLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let slider = NSSlider(
        value: Double(RawImageDecoder.defaultExtendedDynamicRangeAmount),
        minValue: 0,
        maxValue: 2,
        target: nil,
        action: nil
    )
    private let lowLabel = NSTextField(labelWithString: L10n.t("关闭", "Off"))
    private let midLabel = NSTextField(labelWithString: L10n.t("默认", "Default"))
    private let highLabel = NSTextField(labelWithString: L10n.t("最大", "Max"))
    private var updating = false
    private var measuredHeadroom: Float?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        titleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)

        statusLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.alignment = .right
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        detailLabel.font = .systemFont(ofSize: 9)
        detailLabel.textColor = .tertiaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.translatesAutoresizingMaskIntoConstraints = false

        slider.target = self
        slider.action = #selector(sliderChanged)
        slider.isContinuous = true
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.setAccessibilityLabel(L10n.t("RAW 高光余量", "RAW headroom"))
        slider.toolTip = L10n.t(
            "调整 CIRAWFilter 的高光余量：0 关闭 EDR，1 为系统默认，2 为最大。改动会重新解码。",
            "Adjust CIRAWFilter extended dynamic range: 0 disables EDR, 1 is the default, 2 is the maximum. Re-decodes the image."
        )

        midLabel.alignment = .center
        highLabel.alignment = .right
        for label in [lowLabel, midLabel, highLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: 9, weight: .regular)
            label.textColor = .tertiaryLabelColor
            label.translatesAutoresizingMaskIntoConstraints = false
        }

        addSubview(titleLabel)
        addSubview(statusLabel)
        addSubview(slider)
        addSubview(lowLabel)
        addSubview(midLabel)
        addSubview(highLabel)
        addSubview(detailLabel)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleLabel.topAnchor.constraint(equalTo: topAnchor),

            statusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 8),
            statusLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),

            slider.leadingAnchor.constraint(equalTo: leadingAnchor),
            slider.trailingAnchor.constraint(equalTo: trailingAnchor),
            slider.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 7),

            lowLabel.leadingAnchor.constraint(equalTo: slider.leadingAnchor),
            lowLabel.topAnchor.constraint(equalTo: slider.bottomAnchor, constant: 1),
            midLabel.centerXAnchor.constraint(equalTo: slider.centerXAnchor),
            midLabel.centerYAnchor.constraint(equalTo: lowLabel.centerYAnchor),
            highLabel.trailingAnchor.constraint(equalTo: slider.trailingAnchor),
            highLabel.centerYAnchor.constraint(equalTo: lowLabel.centerYAnchor),

            detailLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            detailLabel.topAnchor.constraint(equalTo: lowLabel.bottomAnchor, constant: 3)
        ])

        update(amount: RawImageDecoder.defaultExtendedDynamicRangeAmount, measuredHeadroom: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    /// `measuredHeadroom` 是当前解码结果实测的内容峰值；nil 表示尚未解码完成。
    func update(amount: Float, measuredHeadroom: Float?) {
        updating = true
        slider.doubleValue = min(max(Double(amount), slider.minValue), slider.maxValue)
        self.measuredHeadroom = measuredHeadroom
        updateStatus()
        updating = false
    }

    @objc private func sliderChanged() {
        guard !updating else { return }
        updateStatus()
        onChange?(Float(slider.doubleValue))
    }

    private func updateStatus() {
        let amount = Float(slider.doubleValue)
        let ceiling = RawImageDecoder.headroomCeiling(forExtendedDynamicRangeAmount: amount)
        statusLabel.stringValue = String(format: "%.1f", amount)

        guard let measuredHeadroom else {
            detailLabel.stringValue = L10n.t(
                "解码上限 \(String(format: "%.2f×", ceiling))",
                "Decoder ceiling \(String(format: "%.2f×", ceiling))"
            )
            return
        }

        // 实测峰值低于解码上限时，差值就是默认渲染压住的高光。
        let gap = ceiling - measuredHeadroom
        if gap > 0.15, measuredHeadroom > 1.01 {
            detailLabel.stringValue = L10n.t(
                "峰值 \(String(format: "%.2f×", measuredHeadroom)) · 解码上限 \(String(format: "%.2f×", ceiling)) · 压住 \(String(format: "%.2f×", gap))",
                "Peak \(String(format: "%.2f×", measuredHeadroom)) · ceiling \(String(format: "%.2f×", ceiling)) · \(String(format: "%.2f×", gap)) held back"
            )
        } else {
            detailLabel.stringValue = L10n.t(
                "峰值 \(String(format: "%.2f×", measuredHeadroom)) · 已达解码上限",
                "Peak \(String(format: "%.2f×", measuredHeadroom)) · at decoder ceiling"
            )
        }
    }
}
