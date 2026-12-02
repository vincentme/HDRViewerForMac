import AppKit

/// 内容 / 显示 headroom 的共用刻度。
///
/// 蓝色填充表示图像内容的高光余量，绿色竖标表示当前屏幕可显示的
/// 余量；两者放在同一条轨道上，直接能看出内容是否超出显示能力。
/// 潜在 headroom 是屏幕能力，放在 tooltip 和 Cmd+D HUD 里即可。
final class HeadroomMeterView: NSView {
    var stats: HeadroomStats? {
        didSet {
            toolTip = stats.map {
                L10n.isChinese
                    ? String(
                        format: """
                        内容 headroom：图像自身相对 SDR 白（1×）的高光余量。
                        显示 headroom：当前屏幕可显示的 HDR 余量；内容超过显示时会被压缩。屏幕潜在能力：%.2f×。
                        """,
                        $0.potential
                    )
                    : String(
                        format: """
                        Content headroom: highlight range in the image above SDR white (1×).
                        Display headroom: HDR range the current screen can show; content above it is tone-mapped. Display potential: %.2f×.
                        """,
                        $0.potential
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

        let hint = L10n.t(
            "内容：图像高光余量 · 显示：屏幕可显示范围",
            "Content: image highlights · Display: screen range"
        )
        let hintAttributes: [NSAttributedString.Key: Any] = [
            .font: hintFont,
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        (hint as NSString).draw(
            at: NSPoint(x: 0, y: 36),
            withAttributes: hintAttributes
        )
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
        setAccessibilityValue(
            L10n.isChinese
                ? String(
                    format: "内容 %.2f 倍，显示 %.2f 倍，屏幕潜在 %.2f 倍",
                    stats.content,
                    stats.display,
                    stats.potential
                )
                : String(
                    format: "Content %.2f times, display %.2f times, potential %.2f times",
                    stats.content,
                    stats.display,
                    stats.potential
                )
        )
    }
}
