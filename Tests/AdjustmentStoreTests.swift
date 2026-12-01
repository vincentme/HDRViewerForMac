import XCTest

final class AdjustmentStoreTests: XCTestCase {
    func testPersistsPerImageAndSurvivesReload() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("HDRViewerAdjustments-\(UUID().uuidString)", isDirectory: true)
        let fileURL = directory.appendingPathComponent("adjustments.json")
        defer { try? FileManager.default.removeItem(at: directory) }

        let modificationDate = Date(timeIntervalSince1970: 1_700_000_000)
        let item = ImageItem(
            url: URL(fileURLWithPath: "/tmp/original.jpg"),
            displayPath: "original.jpg",
            modificationDate: modificationDate,
            fileID: Data([0x01, 0x02, 0x03])
        )
        let value = ImageAdjustments(
            exposure: 1.2,
            contrast: 0.3,
            highlights: -0.2,
            shadows: 0.4,
            whites: 0.1,
            blacks: -0.1
        )

        let store = AdjustmentStore(fileURL: fileURL, debounce: 0)
        store.set(value, for: item)
        store.flush()

        let reloaded = AdjustmentStore(fileURL: fileURL, debounce: 0)
        XCTAssertEqual(reloaded.adjustments(for: item), value)

        // 同一文件 ID + 修改时间，即使换到另一个目录也视为同一张图。
        let moved = ImageItem(
            url: URL(fileURLWithPath: "/tmp/renamed.jpg"),
            displayPath: "renamed.jpg",
            modificationDate: modificationDate,
            fileID: Data([0x01, 0x02, 0x03])
        )
        XCTAssertEqual(reloaded.adjustments(for: moved), value)

        // 内容修改后使用新的修改时间 key，不再套用旧调整。
        let modified = ImageItem(
            url: URL(fileURLWithPath: "/tmp/original.jpg"),
            displayPath: "original.jpg",
            modificationDate: modificationDate.addingTimeInterval(1),
            fileID: Data([0x01, 0x02, 0x03])
        )
        XCTAssertEqual(reloaded.adjustments(for: modified), .identity)

        // 全部归零会移除条目。
        reloaded.set(.identity, for: item)
        reloaded.flush()
        let afterReset = AdjustmentStore(fileURL: fileURL, debounce: 0)
        XCTAssertEqual(afterReset.adjustments(for: item), .identity)
    }
}
