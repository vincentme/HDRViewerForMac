import AppKit

/// 外层两栏分割视图。
///
/// 分隔线用 `.thin`（1pt），无论鼠标还是触控板都不容易点中。
/// `NSSplitViewController` 自身是 split view 的 delegate，按 AppKit 头文件
/// 的要求，覆盖 delegate 方法必须调用 super，再把返回的命中区向两侧加宽。
final class MainSplitViewController: NSSplitViewController {
    /// 命中区在分隔线两侧各外扩的距离（pt）。
    private static let dividerHitSlop: CGFloat = 4

    /// 分隔线 0（侧栏右缘）的宽度范围；由 `MainViewController` 按 item 配置同步。
    var sidebarThicknessRange: ClosedRange<CGFloat> = 220...360
    /// 用户拖动侧栏分隔线时回调实际落点，用于钉住宽度。
    var onSidebarDividerMoved: ((CGFloat) -> Void)?

    /// 拦截侧栏分隔线的位置。
    ///
    /// 不调用 `super`：`NSSplitViewController` 只在接口上声明了该方法，
    /// 运行时并没有对应实现，调用会抛 `unrecognized selector`。
    /// 这里自己做范围钳制，并把结果回传，让上层同步宽度约束。
    override func splitView(
        _ splitView: NSSplitView,
        constrainSplitPosition proposedPosition: CGFloat,
        ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
        guard dividerIndex == 0 else { return proposedPosition }
        let clamped = min(max(proposedPosition, sidebarThicknessRange.lowerBound), sidebarThicknessRange.upperBound)
        onSidebarDividerMoved?(clamped)
        return clamped
    }

    override func splitView(
        _ splitView: NSSplitView,
        effectiveRect proposedEffectiveRect: NSRect,
        forDrawnRect drawnRect: NSRect,
        ofDividerAt dividerIndex: Int
    ) -> NSRect {
        let base = super.splitView(
            splitView,
            effectiveRect: proposedEffectiveRect,
            forDrawnRect: drawnRect,
            ofDividerAt: dividerIndex
        )
        // 只加宽横向，纵向保持整条分隔线；再裁到 split view 内，
        // 折叠时即使算出负坐标也不会越界。
        let widened = base.insetBy(dx: -Self.dividerHitSlop, dy: 0)
        let clamped = widened.intersection(splitView.bounds)
        return clamped.isEmpty ? base : clamped
    }
}
