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

    /// 分组网格的方向键目标索引。
    ///
    /// 每个 section 都有独立的行；扁平索引直接加减列数会跨过 section 头部。
    /// 规则：左右在同一行内移动，允许从 section 首/末项跨到相邻 section；
    /// 上下按当前列找相邻行，目标行较窄时落到该行最后一个可见项。
    static func targetIndexInSections(
        from index: Int,
        direction: GridDirection,
        sectionCounts: [Int],
        columns: Int
    ) -> Int? {
        let counts = sectionCounts.filter { $0 > 0 }
        let total = counts.reduce(0, +)
        guard total > 0, columns > 0, index >= 0, index < total else { return nil }

        var section = 0
        var sectionStart = 0
        while section < counts.count, index >= sectionStart + counts[section] {
            sectionStart += counts[section]
            section += 1
        }
        guard section < counts.count else { return nil }

        let count = counts[section]
        let local = index - sectionStart
        let row = local / columns
        let column = local % columns
        let rowCount = (count + columns - 1) / columns

        func rowLength(_ section: Int, _ row: Int) -> Int {
            min(columns, counts[section] - row * columns)
        }

        func flatIndex(section: Int, row: Int, column: Int) -> Int {
            var start = 0
            for i in 0..<section {
                start += counts[i]
            }
            return start + row * columns + column
        }

        switch direction {
        case .left:
            if column > 0 { return index - 1 }
            // section 首项：跨到上一 section 的最后一项；普通行首不跨行。
            guard local == 0, section > 0 else { return nil }
            let previous = section - 1
            let lastRow = (counts[previous] - 1) / columns
            return flatIndex(
                section: previous,
                row: lastRow,
                column: rowLength(previous, lastRow) - 1
            )
        case .right:
            if column + 1 < rowLength(section, row) { return index + 1 }
            // section 末项：跨到下一 section 的首项；普通行末不跨行。
            guard local == count - 1, section + 1 < counts.count else { return nil }
            return flatIndex(section: section + 1, row: 0, column: 0)
        case .up:
            if row > 0 {
                let targetRow = row - 1
                return flatIndex(
                    section: section,
                    row: targetRow,
                    column: min(column, rowLength(section, targetRow) - 1)
                )
            }
            guard section > 0 else { return nil }
            let previous = section - 1
            let lastRow = (counts[previous] - 1) / columns
            return flatIndex(
                section: previous,
                row: lastRow,
                column: min(column, rowLength(previous, lastRow) - 1)
            )
        case .down:
            if row + 1 < rowCount {
                let targetRow = row + 1
                return flatIndex(
                    section: section,
                    row: targetRow,
                    column: min(column, rowLength(section, targetRow) - 1)
                )
            }
            guard section + 1 < counts.count else { return nil }
            let next = section + 1
            return flatIndex(
                section: next,
                row: 0,
                column: min(column, rowLength(next, 0) - 1)
            )
        }
    }
}
