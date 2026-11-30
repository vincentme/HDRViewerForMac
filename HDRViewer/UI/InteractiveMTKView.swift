import AppKit
import MetalKit

final class InteractiveMTKView: MTKView {
    /// 自由缩放（滚轮/捏合）；第二个参数是锚点（视图坐标，y 向下），
    /// 缩放围绕该点进行。
    var onZoom: ((CGFloat, CGPoint?) -> Void)?
    var onPan: ((CGSize) -> Void)?
    /// 双击：适应 ↔ 1:1 切换（已放大时先回到当前模式锚点）。
    var onDoubleClick: (() -> Void)?
    var onMouseDown: (() -> Void)?

    private var lastDragPoint: CGPoint?

    // 键盘导航统一交给文件列表，图像视图不参与 first responder。
    override var acceptsFirstResponder: Bool {
        false
    }

    override func scrollWheel(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        // 触控板双指滚动用于平移，鼠标滚轮用于缩放（围绕指针位置）。
        if event.hasPreciseScrollingDeltas {
            onPan?(CGSize(width: event.scrollingDeltaX, height: -event.scrollingDeltaY))
        } else {
            let raw = exp(Double(event.scrollingDeltaY) * 0.05)
            onZoom?(CGFloat(min(max(raw, 0.5), 2.0)), location)
        }
    }

    override func magnify(with event: NSEvent) {
        onZoom?(max(0.2, 1.0 + event.magnification), convert(event.locationInWindow, from: nil))
    }

    override func mouseDown(with event: NSEvent) {
        // 键盘导航统一交给文件列表；点击图像只把焦点交回列表。
        onMouseDown?()

        if event.clickCount == 2 {
            onDoubleClick?()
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
