import AppKit

/// 胶片条的横向滚动数学：中间留出死区，选中项在死区内移动不滚动；
/// 越过缓冲带时只滚动一个步长，而不是每次跳回中心。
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
        let step = margin
        let target: CGFloat

        if itemFrame.minX < currentOffset + margin {
            // 停在左缓冲带内侧，留下 step 的前进余量。
            target = itemFrame.minX - margin - step
        } else if itemFrame.maxX > currentOffset + viewportWidth - margin {
            // 停在右缓冲带内侧，留下 step 的前进余量。
            target = itemFrame.maxX - viewportWidth + margin + step
        } else {
            return currentOffset
        }

        let maxOffset = max(0, contentWidth - viewportWidth)
        return min(max(0, target), maxOffset)
    }
}
