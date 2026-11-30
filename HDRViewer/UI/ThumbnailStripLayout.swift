import AppKit

/// 胶片条的横向滚动数学：选中项尽量居中，首尾自然贴边。
enum ThumbnailStripLayout {
    static func centeredOffset(
        itemFrame: NSRect,
        viewportWidth: CGFloat,
        contentWidth: CGFloat
    ) -> CGFloat {
        guard viewportWidth > 0 else { return 0 }
        let target = itemFrame.midX - viewportWidth / 2
        let maxOffset = max(0, contentWidth - viewportWidth)
        return min(max(0, target), maxOffset)
    }
}
