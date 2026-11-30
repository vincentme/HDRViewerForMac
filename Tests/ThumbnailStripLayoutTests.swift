import XCTest

final class ThumbnailStripLayoutTests: XCTestCase {
    func testCentersMiddleItem() {
        let offset = ThumbnailStripLayout.centeredOffset(
            itemFrame: NSRect(x: 400, y: 0, width: 100, height: 100),
            viewportWidth: 320,
            contentWidth: 1000
        )
        XCTAssertEqual(offset, 290)
    }

    func testClampsAtStart() {
        let offset = ThumbnailStripLayout.centeredOffset(
            itemFrame: NSRect(x: 0, y: 0, width: 100, height: 100),
            viewportWidth: 320,
            contentWidth: 1000
        )
        XCTAssertEqual(offset, 0)
    }

    func testClampsAtEnd() {
        let offset = ThumbnailStripLayout.centeredOffset(
            itemFrame: NSRect(x: 900, y: 0, width: 100, height: 100),
            viewportWidth: 320,
            contentWidth: 1000
        )
        XCTAssertEqual(offset, 680)
    }

    func testShortContentDoesNotScroll() {
        let offset = ThumbnailStripLayout.centeredOffset(
            itemFrame: NSRect(x: 0, y: 0, width: 100, height: 100),
            viewportWidth: 320,
            contentWidth: 200
        )
        XCTAssertEqual(offset, 0)
    }
}
