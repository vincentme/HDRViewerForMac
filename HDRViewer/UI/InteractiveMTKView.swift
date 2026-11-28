import AppKit
import MetalKit

final class InteractiveMTKView: MTKView {
    var onZoom: ((CGFloat) -> Void)?
    var onPan: ((CGSize) -> Void)?
    var onReset: (() -> Void)?
    var onMouseDown: (() -> Void)?

    private var lastDragPoint: CGPoint?

    // 键盘导航统一交给文件列表，图像视图不参与 first responder。
    override var acceptsFirstResponder: Bool {
        false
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
        // 键盘导航统一交给文件列表；点击图像只把焦点交回列表。
        onMouseDown?()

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
