import XCTest

final class FolderItemMergerTests: XCTestCase {
    private func item(
        _ path: String,
        displayPath: String? = nil,
        modified: TimeInterval = 1,
        fileID: Data? = nil
    ) -> ImageItem {
        ImageItem(
            url: URL(fileURLWithPath: path),
            displayPath: displayPath ?? URL(fileURLWithPath: path).lastPathComponent,
            modificationDate: Date(timeIntervalSince1970: modified),
            fileID: fileID
        )
    }

    func testEmptyDiffReturnsCurrentItems() {
        let current = [item("/root/a.jpg")]
        let result = FolderItemMerger.merge(FolderDiff(), into: current)

        XCTAssertEqual(result.items, current)
        XCTAssertTrue(result.changedURLs.isEmpty)
    }

    func testUpsertAddsAndMarksChangedItems() {
        let unchanged = item("/root/a.jpg", modified: 1)
        let added = item("/root/b.jpg", modified: 1)
        let modified = item("/root/a.jpg", modified: 2)

        var diff = FolderDiff()
        diff.upserts = [unchanged, added]
        let first = FolderItemMerger.merge(diff, into: [unchanged])
        XCTAssertEqual(first.items, [unchanged, added])
        // 新文件只算新增，不算「内容变化」，不需要触发重新解码。
        XCTAssertTrue(first.changedURLs.isEmpty)

        diff.upserts = [modified]
        let second = FolderItemMerger.merge(diff, into: [unchanged])
        XCTAssertEqual(second.changedURLs, [modified.url])
        XCTAssertEqual(second.items, [modified])
    }

    func testRemovalAndDirectoryPrefix() {
        let removed = item("/root/a.jpg")
        let kept = item("/root/keep/b.jpg", displayPath: "keep/b.jpg")
        let nested = item("/root/dir/c.jpg", displayPath: "dir/c.jpg")

        var diff = FolderDiff()
        diff.removals = [removed.url]
        diff.removedDirectoryPrefixes = ["/root/dir"]
        let result = FolderItemMerger.merge(diff, into: [removed, kept, nested])

        XCTAssertEqual(result.items, [kept])
        XCTAssertTrue(result.changedURLs.isEmpty)
    }

    func testMoveMigratesPrefixAndDisplayPath() {
        let id = Data([0x01, 0x02])
        let old = item(
            "/root/old/a.jpg",
            displayPath: "old/a.jpg",
            modified: 5,
            fileID: id
        )
        let move = FolderMove(
            fromPath: "/root/old",
            toPath: "/root/new",
            displayPrefix: "new"
        )
        let result = FolderItemMerger.merge(
            FolderDiff(moves: [move]),
            into: [old]
        )

        XCTAssertEqual(result.items.count, 1)
        let migrated = result.items[0]
        XCTAssertEqual(migrated.url.path, "/root/new/a.jpg")
        XCTAssertEqual(migrated.displayPath, "new/a.jpg")
        XCTAssertEqual(migrated.fileID, id)
        XCTAssertEqual(migrated.modificationDate, old.modificationDate)
        XCTAssertTrue(result.changedURLs.isEmpty)
    }

    func testMoveWithoutDisplayPrefixUsesFileName() {
        let old = item("/root/old/a.jpg", displayPath: "old/a.jpg")
        let move = FolderMove(fromPath: "/root/old", toPath: "/root/new", displayPrefix: "")
        let result = FolderItemMerger.merge(FolderDiff(moves: [move]), into: [old])

        XCTAssertEqual(result.items[0].displayPath, "a.jpg")
    }

    func testSortsNaturally() {
        let ten = item("/root/photo-10.jpg", displayPath: "photo-10.jpg")
        let two = item("/root/photo-2.jpg", displayPath: "photo-2.jpg")

        var diff = FolderDiff()
        diff.upserts = [ten, two]
        let result = FolderItemMerger.merge(diff, into: [])

        XCTAssertEqual(result.items.map(\.displayPath), ["photo-2.jpg", "photo-10.jpg"])
    }
}
