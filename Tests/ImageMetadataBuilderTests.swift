import XCTest
import ImageIO

final class ImageMetadataBuilderTests: XCTestCase {
    func testSingleFrameDropsAnimationFields() {
        let metadata = ImageMetadataBuilder.make(
            width: 100,
            height: 50,
            bitDepth: 8,
            hasAlpha: false,
            frameDelays: [0.1, 0.2],
            loopCount: 3,
            proxyFactor: 2,
            colorSpaceName: "sRGB",
            contentHeadroom: 1,
            orientation: .up
        )

        XCTAssertEqual(metadata.frameCount, 1)
        XCTAssertEqual(metadata.frameDelays, [])
        XCTAssertEqual(metadata.loopCount, 0)
        XCTAssertEqual(metadata.proxyFactor, 2)
    }

    func testMultiFrameKeepsAnimationFields() {
        let metadata = ImageMetadataBuilder.make(
            width: 100,
            height: 50,
            bitDepth: 8,
            hasAlpha: true,
            frameCount: 3,
            frameDelays: [0.1, 0.2, 0.3],
            loopCount: 5,
            colorSpaceName: "P3",
            contentHeadroom: 2,
            orientation: .right
        )

        XCTAssertEqual(metadata.frameCount, 3)
        XCTAssertEqual(metadata.frameDelays, [0.1, 0.2, 0.3])
        XCTAssertEqual(metadata.loopCount, 5)
        XCTAssertTrue(metadata.hasAlpha)
        XCTAssertEqual(metadata.orientation, .right)
    }

    func testNormalizesInvalidValues() {
        let metadata = ImageMetadataBuilder.make(
            width: 0,
            height: -10,
            bitDepth: 0,
            hasAlpha: false,
            frameCount: 0,
            proxyFactor: 0,
            colorSpaceName: "sRGB",
            contentHeadroom: .nan,
            orientation: .up
        )

        XCTAssertEqual(metadata.width, 1)
        XCTAssertEqual(metadata.height, 1)
        XCTAssertEqual(metadata.bitDepth, 1)
        XCTAssertEqual(metadata.frameCount, 1)
        XCTAssertEqual(metadata.proxyFactor, 1)
        XCTAssertEqual(metadata.contentHeadroom, 1)
    }

    func testClampsHeadroomBelowOne() {
        let metadata = ImageMetadataBuilder.make(
            width: 10,
            height: 10,
            bitDepth: 8,
            hasAlpha: false,
            colorSpaceName: "sRGB",
            contentHeadroom: 0.2,
            orientation: .up
        )

        XCTAssertEqual(metadata.contentHeadroom, 1)
    }
}
