import AppKit
import MetalKit

final class InteractiveMTKView: MTKView {
    var onZoom: ((CGFloat) -> Void)?
    var onPan: ((CGSize) -> Void)?
    var onReset: (() -> Void)?

    private var lastDragPoint: CGPoint?

    override var acceptsFirstResponder: Bool {
        true
    }

    override func scrollWheel(with event: NSEvent) {
        // 触控板双指滚动用于平移，鼠标滚轮用于缩放。
        if event.hasPreciseScrollingDeltas {
            onPan?(CGSize(width: event.scrollingDeltaX, height: -event.scrollingDeltaY))
        } else {
            let raw = exp(Double(event.scrollingDeltaY) * 0.05)
            onZoom?(CGFloat(min(max(raw, 0.5), 2.0)))
        }
    }

    override func magnify(with event: NSEvent) {
        onZoom?(max(0.2, 1.0 + event.magnification))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)

        if event.clickCount == 2 {
            onReset?()
            lastDragPoint = nil
            return
        }

        lastDragPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let lastDragPoint else { return }

        let current = convert(event.locationInWindow, from: nil)
        onPan?(CGSize(
            width: current.x - lastDragPoint.x,
            height: current.y - lastDragPoint.y
        ))
        self.lastDragPoint = current
    }

    override func mouseUp(with event: NSEvent) {
        lastDragPoint = nil
    }
}
