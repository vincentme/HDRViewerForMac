import AppKit
import MetalKit

final class InteractiveMTKView: MTKView {
    /// 自由缩放（滚轮/捏合）；第二个参数是锚点（视图坐标，y 向下），
    /// 缩放围绕该点进行。
    var onZoom: ((CGFloat, CGPoint?) -> Void)?
    var onPan: ((CGSize) -> Void)?
    /// 双击：已放大时回到适应；未放大时在适应 ↔ 1:1 间切换。
    var onDoubleClick: ((CGPoint) -> Void)?
    var onMouseDown: (() -> Void)?
    var onContextMenu: ((NSEvent) -> NSMenu?)?

    private var lastDragPoint: CGPoint?

    // 键盘导航统一交给文件列表，图像视图不参与 first responder。
    override var acceptsFirstResponder: Bool {
        false
    }

    override func scrollWheel(with event: NSEvent) {
        // 触控板双指滚动用于平移，鼠标滚轮用于缩放（围绕指针位置）。
        if event.hasPreciseScrollingDeltas {
            onPan?(CGSize(width: event.scrollingDeltaX, height: -event.scrollingDeltaY))
        } else {
            let raw = exp(Double(event.scrollingDeltaY) * 0.05)
            onZoom?(CGFloat(min(max(raw, 0.5), 2.0)), zoomAnchor(for: event))
        }
    }

    override func magnify(with event: NSEvent) {
        onZoom?(max(0.2, 1.0 + event.magnification), zoomAnchor(for: event))
    }

    /// AppKit 视图默认 y 向上，而 `ImageRenderer.anchoredPan` 按 y 向下
    /// 的视图坐标计算；在事件边界统一转成 y-down。
    ///
    /// `locationInWindow` 只保证对鼠标事件有效；magnify 是手势事件，
    /// 因此这里读取当前鼠标位置，保证捏合中心就是光标。
    func zoomAnchor(for event: NSEvent) -> CGPoint {
        let windowPoint: CGPoint
        if event.type == .magnify, let window {
            windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        } else {
            windowPoint = event.locationInWindow
        }
        return viewAnchor(fromWindowPoint: windowPoint)
    }

    func viewAnchor(fromWindowPoint point: CGPoint) -> CGPoint {
        let point = convert(point, from: nil)
        guard !isFlipped else { return point }
        return CGPoint(x: point.x, y: bounds.height - point.y)
    }

    override func mouseDown(with event: NSEvent) {
        // 键盘导航统一交给文件列表；点击图像只把焦点交回列表。
        onMouseDown?()

        if event.clickCount == 2 {
            onDoubleClick?(zoomAnchor(for: event))
            lastDragPoint = nil
            return
        }

        lastDragPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let lastDragPoint else { return }

        // 平移使用 AppKit 原生的 y-up：向上拖动得到正的 panOffset.y，
        // 与 shader 的 NDC y 方向一致。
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

    override func menu(for event: NSEvent) -> NSMenu? {
        onContextMenu?(event)
    }
}
