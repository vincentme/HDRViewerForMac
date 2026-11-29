import AppKit

/// 两个上下窗格之间的可拖动分隔线。
///
/// 视图本身有 9pt 的真实高度，居中骑在分界线上，但只在正中画 1pt 细线。
/// 必须作为最后一个子视图添加（z-order 最高），否则相邻面板会盖住命中区，
/// 拖动就永远点不到这条线。
final class PaneDividerView: NSView {
    /// 拖动增量（pt，向上为正），由容器换算成某个窗格的高度。
    var onDrag: ((CGFloat) -> Void)?

    static let thickness: CGFloat = 9
    private var dragOriginY: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    /// 只在正中画一条 1pt 分隔线，其余区域透明但可命中。
    override func draw(_ dirtyRect: NSRect) {
        let lineY = floor((bounds.height - 1) / 2)
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.minX, y: lineY, width: bounds.width, height: 1).fill()
    }

    override func mouseDown(with event: NSEvent) {
        // 用 window 坐标记录：拖动时 divider 自己也会移动，若用 self 的局部坐标，
        // 坐标系每帧都在变，delta 会忽大忽小导致抖动。
        dragOriginY = event.locationInWindow.y
    }

    override func mouseDragged(with event: NSEvent) {
        let y = event.locationInWindow.y
        let delta = y - dragOriginY
        guard delta != 0 else { return }
        dragOriginY = y
        onDrag?(delta)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .resizeUpDown)
    }
}
