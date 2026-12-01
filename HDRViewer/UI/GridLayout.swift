import AppKit

/// 网格视图的纯布局/导航数学，便于单元测试。
enum GridDirection {
    case left
    case right
    case up
    case down
}

enum GridLayout {
    /// 左右边距。
    static let sectionInset: CGFloat = 20
    /// 单元格横向/纵向间距。
    static let itemSpacing: CGFloat = 18
    /// 一屏允许的最小单元格宽度；窗口再宽也不让单格小于它。
    static let minItemWidth: CGFloat = 150
    /// 单格最大宽度，避免超宽屏上只有两三个巨大缩略图。
    static let maxItemWidth: CGFloat = 260
    /// 图像区高宽比；缩略图仍按原比例 aspect-fit 放进这个区域。
    static let imageAspect: CGFloat = 0.70
    /// 文件名标签占用的高度。
    static let labelHeight: CGFloat = 26

    /// 当前宽度能放下几列。宽度未知时至少一列。
    static func columns(
        forWidth width: CGFloat,
        minItemWidth: CGFloat = minItemWidth
    ) -> Int {
        let usable = width - sectionInset * 2 + itemSpacing
        guard usable > 0 else { return 1 }
        return max(1, Int(usable / (minItemWidth + itemSpacing)))
    }

    /// 单元格宽度：列数固定后均分可用宽度，并夹在最小/最大之间。
    static func itemWidth(
        forWidth width: CGFloat,
        minItemWidth: CGFloat = minItemWidth,
        maxItemWidth: CGFloat = maxItemWidth
    ) -> CGFloat {
        let columnCount = CGFloat(columns(forWidth: width, minItemWidth: minItemWidth))
        let available = max(0, width - sectionInset * 2 - (columnCount - 1) * itemSpacing)
        guard columnCount > 0, available > 0 else { return minItemWidth }
        return min(maxItemWidth, available / columnCount)
    }

    /// 单元格尺寸：上方图像区 + 下方文件名。
    static func itemSize(
        forWidth width: CGFloat,
        minItemWidth: CGFloat = minItemWidth,
        maxItemWidth: CGFloat = maxItemWidth
    ) -> NSSize {
        let width = floor(itemWidth(
            forWidth: width,
            minItemWidth: minItemWidth,
            maxItemWidth: maxItemWidth
        ))
        let height = floor(width * imageAspect) + labelHeight
        return NSSize(width: width, height: height)
    }

    /// 让选中格进入可视区所需的纵向滚动偏移。
    ///
    /// `bottomInset` 是底部悬浮胶片条占用的高度；网格自身不知道胶片条，
    /// 由调用方传入，避免选中格滚到它后面。
    static func scrollOffset(
        itemFrame: NSRect,
        currentOffset: CGFloat,
        viewportHeight: CGFloat,
        contentHeight: CGFloat,
        bottomInset: CGFloat,
        margin: CGFloat = 8
    ) -> CGFloat {
        let visibleHeight = max(0, viewportHeight - bottomInset)
        guard visibleHeight > 0 else { return currentOffset }

        var target = currentOffset
        if itemFrame.minY < currentOffset + margin {
            target = itemFrame.minY - margin
        } else if itemFrame.maxY > currentOffset + visibleHeight - margin {
            target = itemFrame.maxY - visibleHeight + margin
        }

        let maxOffset = max(0, contentHeight - viewportHeight)
        return min(max(0, target), maxOffset)
    }

    /// 方向键目标索引。左右不跨行，上下不绕回，越界返回 nil。
    static func targetIndex(
        from index: Int,
        direction: GridDirection,
        count: Int,
        columns: Int
    ) -> Int? {
        guard count > 0, columns > 0, index >= 0, index < count else { return nil }

        let column = index % columns
        switch direction {
        case .left:
            guard column > 0 else { return nil }
            return index - 1
        case .right:
            guard column < columns - 1, index + 1 < count else { return nil }
            return index + 1
        case .up:
            guard index - columns >= 0 else { return nil }
            return index - columns
        case .down:
            guard index + columns < count else { return nil }
            return index + columns
        }
    }
}
