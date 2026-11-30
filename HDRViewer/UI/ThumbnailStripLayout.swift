import AppKit

/// 胶片条的横向滚动数学：中间留出死区，选中项在死区内移动不滚动；
/// 越过左右缓冲带时才滚动，并把选中项停在缓冲带边缘。
enum ThumbnailStripLayout {
    /// 可视区两侧各留多少缓冲；窄窗口按比例缩小。
    static func margin(for viewportWidth: CGFloat) -> CGFloat {
        min(120, max(48, viewportWidth * 0.2))
    }

    static func scrollOffset(
        itemFrame: NSRect,
        currentOffset: CGFloat,
        viewportWidth: CGFloat,
        contentWidth: CGFloat
    ) -> CGFloat {
        guard viewportWidth > 0 else { return currentOffset }

        let margin = margin(for: viewportWidth)
        guard itemFrame.minX < currentOffset + margin
            || itemFrame.maxX > currentOffset + viewportWidth - margin
        else {
            return currentOffset
        }

        // 越界时居中，重新获得左右缓冲；之后几步在死区内就不必再滚。
        let target = itemFrame.midX - viewportWidth / 2
        let maxOffset = max(0, contentWidth - viewportWidth)
        return min(max(0, target), maxOffset)
    }
}
