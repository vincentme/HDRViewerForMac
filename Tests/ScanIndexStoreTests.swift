import XCTest

/// 扫描索引：跨会话复用的列表快照与内容指纹。
final class ScanIndexStoreTests: XCTestCase {
    private var directory: URL!
    private var root: URL!
    private var indexDirectory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        root = directory.appendingPathComponent("Photos", isDirectory: true)
        indexDirectory = directory.appendingPathComponent("Index", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func item(
        _ path: String,
        modified: TimeInterval = 100,
        fileID: UInt8 = 1,
        size: Int64 = 1000
    ) -> ImageItem {
        ImageItem(
            url: root.appendingPathComponent(path),
            displayPath: path,
            modificationDate: Date(timeIntervalSince1970: modified),
            fileID: Data([fileID]),
            creationDate: Date(timeIntervalSince1970: modified - 10),
            fileSize: size
        )
    }

    func testRoundTripRestoresItemsAndDirectoryStamps() throws {
        let store = ScanIndexStore(directory: indexDirectory)
        let items = [
            item("a.jpg"),
            item("sub/b.heic", modified: 200, fileID: 2, size: 2048)
        ]
        let stamps = [
            root.path: DirectoryStamp(
                fileID: Data([9]),
                modificationDate: Date(timeIntervalSince1970: 50)
            )
        ]
        store.save(root: root, items: items, directories: stamps)

        let snapshot = try XCTUnwrap(store.snapshot(for: root))
        XCTAssertEqual(snapshot.items.map(\.displayPath), ["a.jpg", "sub/b.heic"])
        XCTAssertEqual(snapshot.items.map(\.fileSize), [1000, 2048])
        XCTAssertEqual(snapshot.items[1].modificationDate, Date(timeIntervalSince1970: 200))
        XCTAssertEqual(snapshot.items[1].fileID, Data([2]))
        XCTAssertEqual(snapshot.directories[snapshot.root.path]?.fileID, Data([9]))
        XCTAssertEqual(
            FolderScanner.fingerprint(of: snapshot.items),
            FolderScanner.fingerprint(of: items),
            "索引恢复的列表指纹必须与保存前一致"
        )
    }

    func testCorruptedIndexFallsBack() throws {
        let store = ScanIndexStore(directory: indexDirectory)
        store.save(root: root, items: [item("a.jpg")], directories: [:])

        let files = try FileManager.default.contentsOfDirectory(
            at: indexDirectory,
            includingPropertiesForKeys: nil
        )
        XCTAssertFalse(files.isEmpty)
        for file in files {
            try Data("not a plist".utf8).write(to: file)
        }

        XCTAssertNil(store.snapshot(for: root), "损坏的索引应安全回退到全量扫描")
    }

    func testDifferentRootIsMiss() {
        let store = ScanIndexStore(directory: indexDirectory)
        store.save(root: root, items: [item("a.jpg")], directories: [:])

        let other = directory.appendingPathComponent("Other", isDirectory: true)
        XCTAssertNil(store.snapshot(for: other))
    }

    func testFingerprintIgnoresOrderButDetectsContent() {
        let first = item("a.jpg")
        let second = item("b.jpg", modified: 300, fileID: 2)

        XCTAssertEqual(
            FolderScanner.fingerprint(of: [first, second]),
            FolderScanner.fingerprint(of: [second, first]),
            "排序比较器相等时顺序可能不同，指纹不应因此变化"
        )
        XCTAssertNotEqual(
            FolderScanner.fingerprint(of: [first, second]),
            FolderScanner.fingerprint(of: [first, item("b.jpg", modified: 301, fileID: 2)])
        )
        XCTAssertNotEqual(
            FolderScanner.fingerprint(of: [first]),
            FolderScanner.fingerprint(of: [first, second])
        )
    }

    func testLoadSnapshotReturnsOnMainThread() {
        let store = ScanIndexStore(directory: indexDirectory)
        store.save(root: root, items: [item("a.jpg")], directories: [:])

        let loaded = expectation(description: "snapshot")
        store.loadSnapshot(for: root) { snapshot in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(snapshot?.items.map(\.displayPath), ["a.jpg"])
            loaded.fulfill()
        }
        wait(for: [loaded], timeout: 5)
    }

    func testRemoveDeletesIndex() {
        let store = ScanIndexStore(directory: indexDirectory)
        store.save(root: root, items: [item("a.jpg")], directories: [:])
        store.remove(for: root)

        // remove 与 size 都在同一串行队列上执行，size 回调可作为完成屏障。
        let barrier = expectation(description: "removed")
        store.size { _ in barrier.fulfill() }
        wait(for: [barrier], timeout: 5)

        XCTAssertNil(store.snapshot(for: root))
    }

    func testRemoveAllClearsIndexesAndReportsBytes() {
        let store = ScanIndexStore(directory: indexDirectory)
        store.save(root: root, items: [item("a.jpg")], directories: [:])

        let cleared = expectation(description: "cleared")
        store.removeAll { released in
            XCTAssertGreaterThan(released, 0)
            cleared.fulfill()
        }
        wait(for: [cleared], timeout: 5)

        XCTAssertNil(store.snapshot(for: root))
    }
}
