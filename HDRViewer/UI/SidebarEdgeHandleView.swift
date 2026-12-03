import AppKit

/// 面板折叠后留在窗口边缘的可拖动命中带（目录栏左缘 / 信息面板右缘）。
///
/// 折叠时分隔线只剩一条几乎看不见的 1pt 细线，用户很难重新拉开；
/// 这条 8pt 宽的透明带按下即展开面板，继续拖动还能调整宽度。
/// 展开状态下由 `MainViewController` 隐藏，不抢内容区的点击。
final class SidebarEdgeHandleView: NSView {
    static let width: CGFloat = 8

    /// 按下：宿主展开目录栏并记录拖动起点。
    var onBeginDrag: (() -> Void)?
    /// 拖动：参数是相对按下位置的累计横向位移（向右为正）。
    var onDrag: ((CGFloat) -> Void)?
    /// 松开：宿主恢复手柄显隐。
    var onEndDrag: (() -> Void)?

    private var dragStartX: CGFloat = 0

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func mouseDown(with event: NSEvent) {
        dragStartX = event.locationInWindow.x
        onBeginDrag?()
    }

    override func mouseDragged(with event: NSEvent) {
        let delta = event.locationInWindow.x - dragStartX
        guard delta != 0 else { return }
        onDrag?(delta)
    }

    override func mouseUp(with event: NSEvent) {
        onEndDrag?()
    }
}
