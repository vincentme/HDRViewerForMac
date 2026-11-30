import XCTest

final class ImageIdentityTests: XCTestCase {
    private func item(
        _ path: String,
        fileID: Data? = nil,
        modified: TimeInterval = 1
    ) -> ImageItem {
        ImageItem(
            url: URL(fileURLWithPath: path),
            displayPath: path,
            modificationDate: Date(timeIntervalSince1970: modified),
            fileID: fileID
        )
    }

    func testSameFileFollowsRenameByFileID() {
        let id = Data([0x01, 0x02])
        let before = item("/tmp/a.jpg", fileID: id)
        let after = item("/tmp/b.jpg", fileID: id)

        XCTAssertTrue(before.isSameFile(as: after))
        XCTAssertTrue(before.hasSameContent(as: after))
    }

    func testSamePathIsSameFileEvenIfFileIDChanges() {
        let before = item("/tmp/a.jpg", fileID: Data([0x01]))
        let after = item("/tmp/a.jpg", fileID: Data([0x02]))

        XCTAssertTrue(before.isSameFile(as: after))
        XCTAssertFalse(before.hasSameContent(as: item("/tmp/a.jpg", fileID: Data([0x02]), modified: 2)))
    }

    func testDifferentFilesAreNotSame() {
        XCTAssertFalse(item("/tmp/a.jpg").isSameFile(as: item("/tmp/b.jpg")))
    }

    func testContentVersionRequiresSameModificationDate() {
        let id = Data([0x03])
        let old = item("/tmp/a.jpg", fileID: id, modified: 1)
        let new = item("/tmp/a.jpg", fileID: id, modified: 2)

        XCTAssertTrue(old.isSameFile(as: new))
        XCTAssertFalse(old.hasSameContent(as: new))
    }

    func testCacheKeyPrefersFileIDOverPath() {
        let id = Data([0x0a, 0x0b])
        let before = item("/tmp/a.jpg", fileID: id, modified: 5)
        let renamed = item("/tmp/b.jpg", fileID: id, modified: 5)
        let changed = item("/tmp/b.jpg", fileID: id, modified: 6)

        XCTAssertEqual(before.identity.cacheKey, renamed.identity.cacheKey)
        XCTAssertNotEqual(before.identity.cacheKey, changed.identity.cacheKey)
        XCTAssertTrue(before.identity.storageIdentity.hasPrefix("id:"))
    }

    func testCacheKeyFallsBackToPath() {
        let before = item("/tmp/a.jpg", modified: 5)
        let renamed = item("/tmp/b.jpg", modified: 5)

        XCTAssertNotEqual(before.identity.cacheKey, renamed.identity.cacheKey)
        XCTAssertEqual(before.identity.storageIdentity, "path:/tmp/a.jpg")
    }
}
