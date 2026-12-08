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

    func testRecommendedBytesUsesPhysicalAndAvailableMemory() {
        let gb = 1024 * 1024 * 1024

        // 大内存机器：物理/3 与可用/2 取小，最高 32GB。
        XCTAssertEqual(
            MemoryCachePreferences.recommendedBytes(
                physicalMemory: 96 * gb,
                availableMemory: 64 * gb
            ),
            32 * gb
        )
        // 中等内存：min(物理/3, 可用/2)。
        XCTAssertEqual(
            MemoryCachePreferences.recommendedBytes(
                physicalMemory: 16 * gb,
                availableMemory: 10 * gb
            ),
            5 * gb
        )
        // 小内存：不低于 2GB。
        XCTAssertEqual(
            MemoryCachePreferences.recommendedBytes(
                physicalMemory: 4 * gb,
                availableMemory: 1 * gb
            ),
            2 * gb
        )
        // 拿不到可用内存时退回物理内存的 1/4。
        XCTAssertEqual(
            MemoryCachePreferences.recommendedBytes(
                physicalMemory: 32 * gb,
                availableMemory: nil
            ),
            8 * gb
        )
    }

    func testDerivedBudgetsFollowConfiguredLimit() {
        let mb = 1024 * 1024
        let twoGB = 2 * 1024 * mb
        let eightGB = 8 * 1024 * mb

        // 2GB 时各项取下限，剩余全部给已解码图像。
        XCTAssertEqual(DerivedMemoryBudget.thumbnailBytes(twoGB), 128 * mb)
        XCTAssertEqual(DerivedMemoryBudget.previewBytes(twoGB), 64 * mb)
        XCTAssertEqual(DerivedMemoryBudget.gainMapBytes(twoGB), 256 * mb)
        XCTAssertEqual(DerivedMemoryBudget.frameBytes(twoGB), 128 * mb)
        XCTAssertEqual(
            DerivedMemoryBudget.decodedImageBytes(twoGB),
            twoGB - (128 + 64 + 256 + 128) * mb
        )

        // 调大上限后按比例分配，总和仍然等于总预算。
        XCTAssertEqual(DerivedMemoryBudget.thumbnailBytes(eightGB), eightGB * 5 / 100)
        XCTAssertEqual(DerivedMemoryBudget.previewBytes(eightGB), eightGB * 2 / 100)
        XCTAssertEqual(DerivedMemoryBudget.gainMapBytes(eightGB), eightGB * 8 / 100)
        XCTAssertEqual(DerivedMemoryBudget.frameBytes(eightGB), eightGB * 5 / 100)
        XCTAssertEqual(
            DerivedMemoryBudget.decodedImageBytes(eightGB),
            eightGB - (
                DerivedMemoryBudget.thumbnailBytes(eightGB)
                    + DerivedMemoryBudget.previewBytes(eightGB)
                    + DerivedMemoryBudget.gainMapBytes(eightGB)
                    + DerivedMemoryBudget.frameBytes(eightGB)
            )
        )

        // 超大预算时各项封顶。
        let huge = 64 * 1024 * mb
        XCTAssertEqual(DerivedMemoryBudget.thumbnailBytes(huge), 512 * mb)
        XCTAssertEqual(DerivedMemoryBudget.previewBytes(huge), 256 * mb)
        XCTAssertEqual(DerivedMemoryBudget.gainMapBytes(huge), 1024 * mb)
        XCTAssertEqual(DerivedMemoryBudget.frameBytes(huge), 512 * mb)

        // 小预算时保留下限，缓存不会缩到没有意义。
        XCTAssertEqual(DerivedMemoryBudget.thumbnailBytes(256 * mb), 128 * mb)
        XCTAssertEqual(DerivedMemoryBudget.previewBytes(256 * mb), 64 * mb)
    }
}
