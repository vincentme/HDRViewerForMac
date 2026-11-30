import XCTest

final class ThumbnailStripLayoutTests: XCTestCase {
    func testKeepsOffsetWhileItemInsideDeadZone() {
        // viewport 320，margin 64：可视安全区是 364..556。
        let offset = ThumbnailStripLayout.scrollOffset(
            itemFrame: NSRect(x: 400, y: 0, width: 100, height: 100),
            currentOffset: 300,
            viewportWidth: 320,
            contentWidth: 1000
        )
        XCTAssertEqual(offset, 300)
    }

    func testStepsInWhenItemCrossesRightBuffer() {
        // margin/step 都是 64：只向前滚 208pt，不做整屏居中。
        let offset = ThumbnailStripLayout.scrollOffset(
            itemFrame: NSRect(x: 300, y: 0, width: 100, height: 100),
            currentOffset: 0,
            viewportWidth: 320,
            contentWidth: 1000
        )
        XCTAssertEqual(offset, 208)
    }

    func testStepsBackWhenItemCrossesLeftBuffer() {
        let offset = ThumbnailStripLayout.scrollOffset(
            itemFrame: NSRect(x: 400, y: 0, width: 100, height: 100),
            currentOffset: 500,
            viewportWidth: 320,
            contentWidth: 1000
        )
        XCTAssertEqual(offset, 272)
    }

    func testClampsAtStartAndEnd() {
        let start = ThumbnailStripLayout.scrollOffset(
            itemFrame: NSRect(x: 0, y: 0, width: 100, height: 100),
            currentOffset: 0,
            viewportWidth: 320,
            contentWidth: 1000
        )
        XCTAssertEqual(start, 0)

        let end = ThumbnailStripLayout.scrollOffset(
            itemFrame: NSRect(x: 900, y: 0, width: 100, height: 100),
            currentOffset: 0,
            viewportWidth: 320,
            contentWidth: 1000
        )
        XCTAssertEqual(end, 680)
    }

    func testShortContentDoesNotScroll() {
        let offset = ThumbnailStripLayout.scrollOffset(
            itemFrame: NSRect(x: 0, y: 0, width: 100, height: 100),
            currentOffset: 0,
            viewportWidth: 320,
            contentWidth: 200
        )
        XCTAssertEqual(offset, 0)
    }
}
