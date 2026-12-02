import AppKit

/// 内容 / 显示 headroom 的共用刻度。
///
/// 蓝色填充表示图像内容的高光余量，绿色竖标表示当前屏幕可显示的
/// 余量；两者放在同一条轨道上，直接能看出内容是否超出显示能力。
/// 潜在 headroom 是屏幕能力，放在 tooltip 和 Cmd+D HUD 里即可。
final class HeadroomMeterView: NSView {
    var stats: HeadroomStats? {
        didSet {
            toolTip = stats.map { value in
                let brightness = value.brightness.map {
                    "\(Int(($0 * 100).rounded()))%"
                } ?? "—"
                return L10n.isChinese
                    ? String(
                        format: """
                        内容 headroom：图像自身相对 SDR 白（1×）的高光余量。
                        显示 headroom：当前屏幕可显示的 HDR 余量；内容超过显示时会被压缩。
                        屏幕亮度档位：%@（系统亮度设置，不是 SDR 白占面板峰值亮度的比例）。亮度、参考模式和热状态会影响系统提供的显示 headroom；这里显示的是当前有效值。屏幕潜在能力：%.2f×。
                        """,
                        brightness,
                        value.potential
                    )
                    : String(
                        format: """
                        Content headroom: highlight range in the image above SDR white (1×).
                        Display headroom: HDR range the current screen can show; content above it is tone-mapped.
                        Screen brightness level: %@ (a system brightness setting, not the fraction of panel peak used by SDR white). Brightness, reference mode, and thermal state affect the effective display headroom shown here. Display potential: %.2f×.
                        """,
                        brightness,
                        value.potential
                    )
            }
            updateAccessibility()
            needsDisplay = true
        }
    }

    override var isFlipped: Bool { true }

    private let labelFont = NSFont.systemFont(ofSize: 10)
    private let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
    private let hintFont = NSFont.systemFont(ofSize: 9)

    private let contentColor = Theme.accent
    private let displayColor = NSColor(srgbRed: 0.24, green: 0.72, blue: 0.45, alpha: 1)
    private let warningColor = NSColor.systemOrange

    private var compressionWarning: String? {
        guard let stats, stats.content > stats.display + 0.01 else { return nil }
        if stats.display <= 1.01 {
            return L10n.t(
                "当前为 SDR 显示范围：HDR 高光已压缩",
                "SDR display range: HDR highlights compressed"
            )
        }
        return L10n.t(
            "显示余量不足：HDR 高光已压缩",
            "Display range limited: HDR highlights compressed"
        )
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.t("HDR headroom", "HDR headroom"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let stats else { return }

        let content = max(stats.content, 1)
        let display = max(stats.display, 1)
        let maxValue = max(content, display, 1)
        let barY: CGFloat = 22
        let barHeight: CGFloat = 5
        let barWidth = max(1, bounds.width)

        drawValue(
            title: L10n.t("内容", "Content"),
            value: content,
            color: contentColor,
            at: NSPoint(x: 0, y: 1)
        )
        drawValue(
            title: L10n.t("显示", "Display"),
            value: display,
            color: displayColor,
            at: NSPoint(x: 0, y: 1),
            rightAlignedIn: bounds.width
        )

        let track = NSBezierPath(
            roundedRect: NSRect(x: 0, y: barY, width: barWidth, height: barHeight),
            xRadius: barHeight / 2,
            yRadius: barHeight / 2
        )
        Theme.hairline.setFill()
        track.fill()

        let contentFraction = max(0, min(CGFloat(content / maxValue), 1))
        if contentFraction > 0 {
            let fill = NSBezierPath(
                roundedRect: NSRect(
                    x: 0,
                    y: barY,
                    width: max(2, barWidth * contentFraction),
                    height: barHeight
                ),
                xRadius: barHeight / 2,
                yRadius: barHeight / 2
            )
            contentColor.setFill()
            fill.fill()
        }

        let displayFraction = max(0, min(CGFloat(display / maxValue), 1))
        let markerX = min(max(barWidth * displayFraction, 1), barWidth - 1)
        let marker = NSBezierPath()
        marker.move(to: NSPoint(x: markerX, y: barY - 3))
        marker.line(to: NSPoint(x: markerX, y: barY + barHeight + 3))
        marker.lineWidth = 2.5
        marker.lineCapStyle = .round
        displayColor.setStroke()
        marker.stroke()

        displayColor.setFill()
        NSBezierPath(
            ovalIn: NSRect(x: markerX - 2, y: barY - 6, width: 4, height: 4)
        ).fill()

        let hintAttributes: [NSAttributedString.Key: Any] = [
            .font: hintFont,
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        let hint = L10n.t(
            "内容：图像高光余量 · 显示：屏幕可显示范围",
            "Content: image highlights · Display: screen range"
        )
        (hint as NSString).draw(
            at: NSPoint(x: 0, y: 34),
            withAttributes: hintAttributes
        )

        let brightness = stats.brightness.map {
            "\(Int(($0 * 100).rounded()))%"
        } ?? "—"
        let brightnessHint = stats.brightness == nil
            ? L10n.t(
                "屏幕亮度档位不可读 · 显示余量由系统决定",
                "Screen brightness level unavailable · display range is system-managed"
            )
            : L10n.t(
                "屏幕亮度档位 \(brightness) · 亮度会影响显示余量",
                "Brightness level \(brightness) · affects display range"
            )
        (brightnessHint as NSString).draw(
            at: NSPoint(x: 0, y: 47),
            withAttributes: hintAttributes
        )

        if let warning = compressionWarning {
            let warningAttributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 9, weight: .medium),
                .foregroundColor: warningColor
            ]
            (warning as NSString).draw(
                at: NSPoint(x: 0, y: 60),
                withAttributes: warningAttributes
            )
        }
    }

    private func drawValue(
        title: String,
        value: Float,
        color: NSColor,
        at point: NSPoint,
        rightAlignedIn width: CGFloat? = nil
    ) {
        let text = NSMutableAttributedString(
            string: "\(title) ",
            attributes: [
                .font: labelFont,
                .foregroundColor: NSColor.secondaryLabelColor
            ]
        )
        text.append(NSAttributedString(
            string: String(format: "%.2f×", value),
            attributes: [
                .font: valueFont,
                .foregroundColor: color
            ]
        ))
        let size = text.size()
        let x = width.map { $0 - size.width } ?? point.x
        text.draw(at: NSPoint(x: x, y: point.y))
    }

    private func updateAccessibility() {
        guard let stats else {
            setAccessibilityValue(nil)
            return
        }
        let brightness = stats.brightness.map {
            "\(Int(($0 * 100).rounded()))%"
        } ?? "—"
        var value = L10n.isChinese
            ? String(
                format: "内容 %.2f 倍，显示 %.2f 倍，屏幕潜在 %.2f 倍，屏幕亮度档位 %@",
                stats.content,
                stats.display,
                stats.potential,
                brightness
            )
            : String(
                format: "Content %.2f times, display %.2f times, potential %.2f times, brightness level %@",
                stats.content,
                stats.display,
                stats.potential,
                brightness
            )
        if let warning = compressionWarning {
            value += "，" + warning
        }
        setAccessibilityValue(value)
    }
}
