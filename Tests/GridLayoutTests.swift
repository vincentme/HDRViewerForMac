import XCTest

/// 网格列数与方向键导航的纯数学；不依赖 AppKit 视图生命周期。
final class GridLayoutTests: XCTestCase {
    func testColumnCountAdaptsToWidth() {
        XCTAssertEqual(GridLayout.columns(forWidth: 0), 1)
        XCTAssertEqual(GridLayout.columns(forWidth: 420), 2)
        XCTAssertEqual(GridLayout.columns(forWidth: 800), 4)
        XCTAssertEqual(GridLayout.columns(forWidth: 1000), 5)
        XCTAssertEqual(GridLayout.columns(forWidth: 1200), 7)
    }

    func testItemWidthFillsAvailableWidth() {
        for width in [420.0, 800.0, 1000.0, 1200.0] {
            let columns = CGFloat(GridLayout.columns(forWidth: width))
            let itemWidth = GridLayout.itemWidth(forWidth: width)
            let total = columns * itemWidth
                + max(0, columns - 1) * GridLayout.itemSpacing
                + GridLayout.sectionInset * 2
            XCTAssertLessThanOrEqual(total, width + 0.001, "宽度 \(width) 不应溢出")
            XCTAssertGreaterThanOrEqual(itemWidth, GridLayout.minItemWidth - 0.001)
            XCTAssertLessThanOrEqual(itemWidth, GridLayout.maxItemWidth + 0.001)
        }
    }

    func testItemSizeKeepsLabelHeight() {
        let size = GridLayout.itemSize(forWidth: 800)
        XCTAssertEqual(size.width, floor(GridLayout.itemWidth(forWidth: 800)))
        XCTAssertEqual(size.height, floor(size.width * GridLayout.imageAspect) + GridLayout.labelHeight)
        XCTAssertGreaterThan(size.height, size.width * 0.5)
    }

    func testHorizontalNavigationStaysInRow() {
        XCTAssertNil(GridLayout.targetIndex(from: 0, direction: .left, count: 10, columns: 4))
        XCTAssertNil(GridLayout.targetIndex(from: 3, direction: .right, count: 10, columns: 4))
        XCTAssertEqual(GridLayout.targetIndex(from: 2, direction: .right, count: 10, columns: 4), 3)
        XCTAssertNil(GridLayout.targetIndex(from: 4, direction: .left, count: 10, columns: 4))
        XCTAssertEqual(GridLayout.targetIndex(from: 5, direction: .left, count: 10, columns: 4), 4)
    }

    func testVerticalNavigationDoesNotWrapOrOvershoot() {
        XCTAssertEqual(GridLayout.targetIndex(from: 1, direction: .down, count: 10, columns: 4), 5)
        XCTAssertEqual(GridLayout.targetIndex(from: 5, direction: .down, count: 10, columns: 4), 9)
        XCTAssertNil(GridLayout.targetIndex(from: 6, direction: .down, count: 10, columns: 4))
        XCTAssertEqual(GridLayout.targetIndex(from: 4, direction: .up, count: 10, columns: 4), 0)
        XCTAssertNil(GridLayout.targetIndex(from: 3, direction: .up, count: 10, columns: 4))
    }

    func testPartialLastRow() {
        // 最后一行只有 2 个：从上一行第 3/4 列向下没有目标。
        XCTAssertEqual(GridLayout.targetIndex(from: 1, direction: .down, count: 6, columns: 4), 5)
        XCTAssertNil(GridLayout.targetIndex(from: 2, direction: .down, count: 6, columns: 4))
        XCTAssertNil(GridLayout.targetIndex(from: 3, direction: .down, count: 6, columns: 4))
    }

    func testScrollOffsetFollowsSelectionBelowViewport() {
        let frame = NSRect(x: 20, y: 1380, width: 182, height: 153)
        let offset = GridLayout.scrollOffset(
            itemFrame: frame,
            currentOffset: 0,
            viewportHeight: 770,
            contentHeight: 2886,
            bottomInset: 136
        )
        // 可视高度 634：选中格底部 + 8pt 间距停在胶片条上方。
        XCTAssertEqual(offset, 1533 - 634 + 8)
    }

    func testScrollOffsetFollowsSelectionAboveViewport() {
        let frame = NSRect(x: 20, y: 183, width: 182, height: 153)
        let offset = GridLayout.scrollOffset(
            itemFrame: frame,
            currentOffset: 900,
            viewportHeight: 770,
            contentHeight: 2886,
            bottomInset: 136
        )
        XCTAssertEqual(offset, 175)
    }

    func testScrollOffsetKeepsVisibleSelectionStill() {
        let frame = NSRect(x: 20, y: 300, width: 182, height: 153)
        let offset = GridLayout.scrollOffset(
            itemFrame: frame,
            currentOffset: 44,
            viewportHeight: 770,
            contentHeight: 2886,
            bottomInset: 136
        )
        XCTAssertEqual(offset, 44)
    }

    func testScrollOffsetClampsToContentBounds() {
        let frame = NSRect(x: 20, y: 2700, width: 182, height: 153)
        let offset = GridLayout.scrollOffset(
            itemFrame: frame,
            currentOffset: 0,
            viewportHeight: 770,
            contentHeight: 2886,
            bottomInset: 136
        )
        XCTAssertEqual(offset, 2886 - 770)

        let top = GridLayout.scrollOffset(
            itemFrame: NSRect(x: 20, y: 12, width: 182, height: 153),
            currentOffset: 500,
            viewportHeight: 770,
            contentHeight: 2886,
            bottomInset: 136
        )
        XCTAssertEqual(top, 4)
    }

    func testScrollOffsetWithoutInsetOrViewport() {
        let frame = NSRect(x: 20, y: 700, width: 182, height: 153)
        let offset = GridLayout.scrollOffset(
            itemFrame: frame,
            currentOffset: 600,
            viewportHeight: 770,
            contentHeight: 2886,
            bottomInset: 0
        )
        XCTAssertEqual(offset, 600)

        let noViewport = GridLayout.scrollOffset(
            itemFrame: frame,
            currentOffset: 600,
            viewportHeight: 0,
            contentHeight: 2886,
            bottomInset: 0
        )
        XCTAssertEqual(noViewport, 600)
    }

    func testInvalidInputsReturnNil() {
        XCTAssertNil(GridLayout.targetIndex(from: 0, direction: .down, count: 0, columns: 4))
        XCTAssertNil(GridLayout.targetIndex(from: -1, direction: .down, count: 10, columns: 4))
        XCTAssertNil(GridLayout.targetIndex(from: 10, direction: .up, count: 10, columns: 4))
        XCTAssertNil(GridLayout.targetIndex(from: 0, direction: .right, count: 10, columns: 0))
    }
}
