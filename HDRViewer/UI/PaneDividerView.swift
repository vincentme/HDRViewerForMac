import AppKit

/// 两个上下窗格之间的可拖动分隔线。
///
/// 用 Auto Layout + 自定义拖动代替 `NSSplitViewController`：后者在初始厚度和
/// 折叠状态上都不可控（探针验证 `setPosition` 对它无效），而这里只需要一条
/// 能改高度的细线。
final class PaneDividerView: NSView {
    /// 拖动增量（pt，向上为正），由容器换算成某个窗格的高度。
    var onDrag: ((CGFloat) -> Void)?

    private var dragOriginY: CGFloat = 0
    private let hitInset: CGFloat = 4

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.separatorColor.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    /// 视觉上只有 1pt，但把可点击区域向上向下各扩 4pt，便于抓取。
    override func hitTest(_ point: NSPoint) -> NSView? {
        let expanded = bounds.insetBy(dx: 0, dy: -hitInset)
        return expanded.contains(point) ? self : super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        dragOriginY = convert(event.locationInWindow, from: nil).y
    }

    override func mouseDragged(with event: NSEvent) {
        let y = convert(event.locationInWindow, from: nil).y
        let delta = y - dragOriginY
        guard delta != 0 else { return }
        dragOriginY = y
        onDrag?(delta)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds.insetBy(dx: 0, dy: -hitInset), cursor: .resizeUpDown)
    }
}
