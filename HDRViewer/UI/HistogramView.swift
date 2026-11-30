import AppKit

/// HDR 亮度 / RGB 直方图：横轴为相对 SDR 白的 EV，纵轴为 log 计数。
///
/// 图上标出 1×（SDR 白）和内容 headroom；没有图像时显示占位。
final class HistogramView: NSView {
    enum Mode {
        case luminance
        case rgb
    }

    var histogram: ImageHistogram? {
        didSet { needsDisplay = true }
    }

    var mode: Mode = .luminance {
        didSet { needsDisplay = true }
    }

    private let labelFont = NSFont.systemFont(ofSize: 9, weight: .regular)
    private static let redColor = NSColor(srgbRed: 1.0, green: 0.28, blue: 0.25, alpha: 1)
    private static let greenColor = NSColor(srgbRed: 0.22, green: 0.78, blue: 0.42, alpha: 1)
    private static let blueColor = NSColor(srgbRed: 0.30, green: 0.55, blue: 1.0, alpha: 1)

    override func draw(_ dirtyRect: NSRect) {
        let background = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
        Theme.hairline.setFill()
        background.fill()

        let plot = NSRect(
            x: 8,
            y: 6,
            width: max(1, bounds.width - 16),
            height: max(1, bounds.height - 24)
        )

        guard let histogram,
              histogram.luminance.count == ImageHistogram.binCount,
              histogram.red.count == ImageHistogram.binCount,
              histogram.green.count == ImageHistogram.binCount,
              histogram.blue.count == ImageHistogram.binCount
        else {
            drawPlaceholder(in: plot)
            return
        }

        drawGrid(in: plot)

        switch mode {
        case .luminance:
            guard let maxCount = histogram.luminance.max(), maxCount > 0 else {
                drawPlaceholder(in: plot)
                return
            }
            drawBars(
                bins: histogram.luminance,
                maxCount: maxCount,
                in: plot,
                color: Theme.accent,
                fillAlpha: 0.38,
                strokeAlpha: 0.85
            )
        case .rgb:
            let channels: [(bins: [Float], color: NSColor)] = [
                (histogram.red, Self.redColor),
                (histogram.green, Self.greenColor),
                (histogram.blue, Self.blueColor)
            ]
            let maxCount = channels.reduce(Float(0)) { max($0, $1.bins.max() ?? 0) }
            guard maxCount > 0 else {
                drawPlaceholder(in: plot)
                return
            }
            for channel in channels {
                drawBars(
                    bins: channel.bins,
                    maxCount: maxCount,
                    in: plot,
                    color: channel.color,
                    fillAlpha: 0.14,
                    strokeAlpha: 0.9
                )
            }
        }

        drawMarkers(histogram, in: plot)
    }

    private func drawGrid(in plot: NSRect) {
        Theme.hairline.setStroke()
        let baseline = NSBezierPath()
        baseline.move(to: NSPoint(x: plot.minX, y: plot.minY))
        baseline.line(to: NSPoint(x: plot.maxX, y: plot.minY))
        baseline.lineWidth = 1
        baseline.stroke()

        for index in 1...3 {
            let y = plot.minY + plot.height * CGFloat(index) / 4
            let line = NSBezierPath()
            line.move(to: NSPoint(x: plot.minX, y: y))
            line.line(to: NSPoint(x: plot.maxX, y: y))
            line.lineWidth = 1
            Theme.hairline.setStroke()
            line.stroke()
        }
    }

    private func drawBars(
        bins: [Float],
        maxCount: Float,
        in plot: NSRect,
        color: NSColor,
        fillAlpha: CGFloat,
        strokeAlpha: CGFloat
    ) {
        let logMax = log1p(maxCount)
        guard logMax > 0 else { return }

        let barWidth = plot.width / CGFloat(bins.count)
        let path = NSBezierPath()
        path.move(to: NSPoint(x: plot.minX, y: plot.minY))
        for (index, count) in bins.enumerated() {
            let height = CGFloat(log1p(count) / logMax) * plot.height
            let x = plot.minX + CGFloat(index) * barWidth
            path.line(to: NSPoint(x: x, y: plot.minY + height))
            path.line(to: NSPoint(x: x + barWidth, y: plot.minY + height))
        }
        path.line(to: NSPoint(x: plot.maxX, y: plot.minY))
        path.close()

        color.withAlphaComponent(fillAlpha).setFill()
        path.fill()
        color.withAlphaComponent(strokeAlpha).setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    private func drawMarkers(_ histogram: ImageHistogram, in plot: NSRect) {
        let span = histogram.maxEV - histogram.minEV
        guard span > 0 else { return }

        func x(forEV ev: Float) -> CGFloat {
            let clamped = min(max(ev, histogram.minEV), histogram.maxEV)
            return plot.minX + CGFloat((clamped - histogram.minEV) / span) * plot.width
        }

        let sdrX = x(forEV: 0)
        strokeMarker(x: sdrX, in: plot, color: .secondaryLabelColor, dashed: true)
        drawLabel("1×", at: sdrX, in: plot, color: .secondaryLabelColor)

        guard histogram.contentHeadroom > 1.01 else { return }

        let contentEV = log2(max(histogram.contentHeadroom, 1))
        let contentX = x(forEV: contentEV)
        strokeMarker(x: contentX, in: plot, color: Theme.accent, dashed: false)
        drawLabel(
            String(format: "%.1f×", histogram.contentHeadroom),
            at: contentX,
            in: plot,
            color: Theme.accent
        )
    }

    private func strokeMarker(x: CGFloat, in plot: NSRect, color: NSColor, dashed: Bool) {
        let line = NSBezierPath()
        line.move(to: NSPoint(x: x, y: plot.minY))
        line.line(to: NSPoint(x: x, y: plot.maxY))
        line.lineWidth = 1
        if dashed {
            line.setLineDash([3, 3], count: 2, phase: 0)
        }
        color.withAlphaComponent(0.65).setStroke()
        line.stroke()
    }

    private func drawLabel(_ text: String, at x: CGFloat, in plot: NSRect, color: NSColor) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: labelFont,
            .foregroundColor: color
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let clampedX = min(max(x - size.width / 2, plot.minX), plot.maxX - size.width)
        let y = plot.maxY + 4
        (text as NSString).draw(at: NSPoint(x: clampedX, y: y), withAttributes: attributes)
    }

    private func drawPlaceholder(in plot: NSRect) {
        let text = L10n.t("选择图像查看直方图", "Select an image to view the histogram")
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let point = NSPoint(
            x: plot.midX - size.width / 2,
            y: plot.midY - size.height / 2
        )
        (text as NSString).draw(at: point, withAttributes: attributes)
    }
}
