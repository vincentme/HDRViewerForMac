import AppKit

/// 外层两栏分割视图。
///
/// 分隔线用 `.thin`（1pt），无论鼠标还是触控板都不容易点中。
/// `NSSplitViewController` 自身是 split view 的 delegate，按 AppKit 头文件
/// 的要求，覆盖 delegate 方法必须调用 super，再把返回的命中区向两侧加宽。
final class MainSplitViewController: NSSplitViewController {
    /// 命中区在分隔线两侧各外扩的距离（pt）。
    private static let dividerHitSlop: CGFloat = 4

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
