import XCTest
@testable import HDRViewer

final class PhotoDateStoreTests: XCTestCase {
    func testPersistsAndReloadsDates() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhotoDateStoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("photo-dates.json")
        let first = Date(timeIntervalSince1970: 1_700_000_000)
        let second = Date(timeIntervalSince1970: 1_700_000_120)

        let store = PhotoDateStore(fileURL: fileURL, debounce: 0)
        store.set(first, for: "first|1")
        store.set(second, for: "second|2")
        store.flush()

        let reloaded = PhotoDateStore(fileURL: fileURL, debounce: 0)
        XCTAssertEqual(
            reloaded.date(for: "first|1")?.timeIntervalSince1970 ?? 0,
            first.timeIntervalSince1970,
            accuracy: 0.001
        )
        XCTAssertEqual(
            reloaded.date(for: "second|2")?.timeIntervalSince1970 ?? 0,
            second.timeIntervalSince1970,
            accuracy: 0.001
        )
        XCTAssertEqual(
            reloaded.dates(for: ["first|1", "second|2", "missing"]).count,
            2
        )
    }
}
