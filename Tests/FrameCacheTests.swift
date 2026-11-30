import XCTest
import CoreImage
import CoreGraphics

/// 帧缓存的 LRU 与并发安全；帧解码在后台、展示在主线程，两边会同时读写。
final class FrameCacheTests: XCTestCase {
    private func image(side: CGFloat) -> CIImage {
        CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: side, height: side))
    }

    func testEvictsLeastRecentlyUsed() {
        let cache = FrameCache(budgetBytes: 16 * 1024 * 1024)
        let frame = image(side: 1024)  // 1024 × 1024 × 8 = 8MB

        cache.store(frame, for: 0)
        cache.store(frame, for: 1)
        XCTAssertEqual(cache.count, 2)

        _ = cache.image(for: 0)  // 0 变成最近使用
        cache.store(frame, for: 2)  // 24MB 超过预算，淘汰最久未用的 1

        XCTAssertNil(cache.image(for: 1))
        XCTAssertNotNil(cache.image(for: 0))
        XCTAssertNotNil(cache.image(for: 2))
        XCTAssertEqual(cache.count, 2)
        XCTAssertEqual(cache.usedBytes, 16 * 1024 * 1024)
    }

    func testOversizedFrameIsNotCached() {
        let cache = FrameCache(budgetBytes: 16 * 1024 * 1024)
        cache.store(image(side: 2048), for: 0)  // 32MB，单帧超预算

        XCTAssertEqual(cache.count, 0)
        XCTAssertEqual(cache.usedBytes, 0)
        XCTAssertNil(cache.image(for: 0))
    }

    func testConcurrentAccessDoesNotCrash() {
        let cache = FrameCache(budgetBytes: 16 * 1024 * 1024)
        let frame = image(side: 64)

        DispatchQueue.concurrentPerform(iterations: 4000) { iteration in
            let index = iteration % 64
            switch iteration % 5 {
            case 0:
                cache.store(frame, for: index)
            case 1:
                _ = cache.image(for: index)
            case 2:
                _ = cache.count
            case 3:
                _ = cache.usedBytes
            default:
                if iteration % 97 == 0 {
                    cache.removeAll()
                }
            }
        }
    }
}
