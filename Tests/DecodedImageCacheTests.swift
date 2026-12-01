import XCTest
import CoreImage
import CoreGraphics
import ImageIO

final class DecodedImageCacheTests: XCTestCase {
    private func loaded(side: CGFloat) -> LoadedImage {
        let image = CIImage(color: .gray).cropped(
            to: CGRect(x: 0, y: 0, width: side, height: side)
        )
        let metadata = ImageMetadata(
            width: Int(side),
            height: Int(side),
            bitDepth: 8,
            hasAlpha: false,
            frameCount: 1,
            colorSpaceName: "sRGB",
            contentHeadroom: 1,
            orientation: .up
        )
        return LoadedImage(image: image, metadata: metadata)
    }

    func testSmallImageHitsCache() {
        let cache = DecodedImageCache(totalBytes: 1024 * 1024 * 1024)
        let image = loaded(side: 1024)  // 8MB

        XCTAssertEqual(cache.store(image, key: "small"), .small)
        XCTAssertTrue(cache.contains(key: "small"))
        XCTAssertEqual(cache.immediateImage(for: "small")?.metadata.width, 1024)
        XCTAssertFalse(cache.touchLarge(key: "small"))
    }

    func testOversizedImageIsSkipped() {
        let cache = DecodedImageCache(totalBytes: 1024 * 1024 * 1024)
        let image = loaded(side: 12_000)  // 1.1GB，超过单张大图上限

        XCTAssertEqual(cache.store(image, key: "huge"), .skipped)
        XCTAssertFalse(cache.contains(key: "huge"))
        XCTAssertNil(cache.immediateImage(for: "huge"))
    }

    func testLargeImagesUseLRUAndPin() {
        let cache = DecodedImageCache(totalBytes: 2 * 1024 * 1024 * 1024)
        let image = loaded(side: 6000)  // 288MB，超过小图阈值

        XCTAssertEqual(cache.store(image, key: "a"), .large)
        cache.pin(key: "a")
        XCTAssertEqual(cache.store(image, key: "b"), .large)
        XCTAssertEqual(cache.store(image, key: "c"), .large)
        XCTAssertEqual(cache.store(image, key: "d"), .large)
        XCTAssertEqual(cache.store(image, key: "e"), .large)
        // 第六张超过 1.5GB 大图预算；b 是最久未用且未 pin 的。
        XCTAssertEqual(cache.store(image, key: "f"), .large)

        XCTAssertNotNil(cache.immediateImage(for: "a"))
        XCTAssertNil(cache.immediateImage(for: "b"))
        XCTAssertNotNil(cache.immediateImage(for: "f"))
    }

    func testTouchLargeRefreshesLRU() {
        let cache = DecodedImageCache(totalBytes: 2 * 1024 * 1024 * 1024)
        let image = loaded(side: 6000)

        for key in ["a", "b", "c", "d", "e"] {
            XCTAssertEqual(cache.store(image, key: key), .large)
        }
        XCTAssertTrue(cache.touchLarge(key: "a"))
        cache.pin(key: "e")
        XCTAssertEqual(cache.store(image, key: "f"), .large)

        // a 刚被 touch，应该保留；最久未用的 b 被淘汰。
        XCTAssertNotNil(cache.immediateImage(for: "a"))
        XCTAssertNil(cache.immediateImage(for: "b"))
    }

    func testLargeReplacementRemovesSmallVersion() {
        let cache = DecodedImageCache(totalBytes: 2 * 1024 * 1024 * 1024)

        XCTAssertEqual(cache.store(loaded(side: 1024), key: "same"), .small)
        XCTAssertEqual(cache.store(loaded(side: 6000), key: "same"), .large)
        XCTAssertEqual(cache.immediateImage(for: "same")?.metadata.width, 6000)
    }

    func testTrimNonCurrentKeepsCurrentAndDropsOldLargeEntries() {
        let cache = DecodedImageCache(totalBytes: 2 * 1024 * 1024 * 1024)
        let image = loaded(side: 6000)  // 288MB

        for key in ["a", "b", "c", "d", "e"] {
            XCTAssertEqual(cache.store(image, key: key), .large)
        }
        cache.pin(key: "e")
        cache.trimNonCurrent(toFraction: 0.1, keeping: ["e"])

        XCTAssertNotNil(cache.immediateImage(for: "e"))
        XCTAssertNil(cache.immediateImage(for: "a"))
        XCTAssertNil(cache.immediateImage(for: "b"))
        XCTAssertNil(cache.immediateImage(for: "c"))
        XCTAssertNil(cache.immediateImage(for: "d"))
    }

    func testCriticalTrimClearsSmallCache() {
        let cache = DecodedImageCache(totalBytes: 1024 * 1024 * 1024)
        cache.store(loaded(side: 1024), key: "small")
        cache.trimNonCurrent(toFraction: 0, keeping: [])
        XCTAssertFalse(cache.contains(key: "small"))
    }

    func testApplyBudgetClearsCache() {
        let cache = DecodedImageCache(totalBytes: 1024 * 1024 * 1024)
        cache.store(loaded(side: 1024), key: "a")

        cache.applyBudget(totalBytes: 2 * 1024 * 1024 * 1024)
        XCTAssertFalse(cache.contains(key: "a"))
        XCTAssertNil(cache.immediateImage(for: "a"))
    }
}
