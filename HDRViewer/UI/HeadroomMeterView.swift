import AppKit

/// 内容 / 显示 / 潜在 headroom 的紧凑读数与比例条。
final class HeadroomMeterView: NSView {
    var stats: HeadroomStats? {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    private let labelFont = NSFont.systemFont(ofSize: 10)
    private let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)

    override func draw(_ dirtyRect: NSRect) {
        guard let stats else { return }

        let rows: [(String, Float, NSColor)] = [
            ("内容", stats.content, Theme.accent),
            ("显示", stats.display, NSColor(srgbRed: 0.24, green: 0.72, blue: 0.45, alpha: 1)),
            ("潜在", stats.potential, NSColor.secondaryLabelColor.withAlphaComponent(0.55))
        ]
        let maxValue = max(stats.content, stats.display, stats.potential, 1)
        let barX: CGFloat = 34
        let valueWidth: CGFloat = 46
        let barWidth = max(1, bounds.width - barX - valueWidth)

        for (index, row) in rows.enumerated() {
            let (title, value, color) = row
            let y = CGFloat(index) * 20

            let labelAttributes: [NSAttributedString.Key: Any] = [
                .font: labelFont,
                .foregroundColor: NSColor.secondaryLabelColor
            ]
            (title as NSString).draw(at: NSPoint(x: 0, y: y + 2), withAttributes: labelAttributes)

            let track = NSBezierPath(
                roundedRect: NSRect(x: barX, y: y + 8, width: barWidth, height: 4),
                xRadius: 2,
                yRadius: 2
            )
            Theme.hairline.setFill()
            track.fill()

            let fraction = max(0, min(CGFloat(value / maxValue), 1))
            if fraction > 0 {
                let fill = NSBezierPath(
                    roundedRect: NSRect(x: barX, y: y + 8, width: max(2, barWidth * fraction), height: 4),
                    xRadius: 2,
                    yRadius: 2
                )
                color.setFill()
                fill.fill()
            }

            let valueText = String(format: "%.2f×", value)
            let valueAttributes: [NSAttributedString.Key: Any] = [
                .font: valueFont,
                .foregroundColor: NSColor.labelColor
            ]
            let valueSize = (valueText as NSString).size(withAttributes: valueAttributes)
            (valueText as NSString).draw(
                at: NSPoint(x: bounds.width - valueSize.width, y: y + 2),
                withAttributes: valueAttributes
            )
        }
    }
}
