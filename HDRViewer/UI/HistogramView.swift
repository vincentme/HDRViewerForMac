import AppKit

/// HDR 亮度直方图：横轴为相对 SDR 白的 EV，纵轴为 log 计数。
///
/// 图上标出 1×（SDR 白）和内容 headroom；没有图像时显示占位网格。
final class HistogramView: NSView {
    var histogram: ImageHistogram? {
        didSet { needsDisplay = true }
    }

    private let labelFont = NSFont.systemFont(ofSize: 9, weight: .regular)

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
              histogram.bins.count == ImageHistogram.binCount,
              let maxCount = histogram.bins.max(),
              maxCount > 0
        else {
            drawPlaceholder(in: plot)
            return
        }

        drawGrid(in: plot)
        drawBars(histogram, in: plot, maxCount: maxCount)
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

    private func drawBars(_ histogram: ImageHistogram, in plot: NSRect, maxCount: Float) {
        let logMax = log1p(maxCount)
        let bins = histogram.bins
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

        Theme.accent.withAlphaComponent(0.38).setFill()
        path.fill()
        Theme.accent.withAlphaComponent(0.85).setStroke()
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
        let text = "选择图像查看直方图"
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
