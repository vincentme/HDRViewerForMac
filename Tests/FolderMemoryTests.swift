import XCTest

/// 每个目录「上次查看的那张」。
final class FolderMemoryTests: XCTestCase {
    private let folder = URL(fileURLWithPath: "/tmp/folder")

    private func item(_ name: String, fileID: Data? = nil, day: TimeInterval = 0) -> ImageItem {
        ImageItem(
            url: folder.appendingPathComponent(name),
            displayPath: name,
            modificationDate: Date(timeIntervalSince1970: day),
            fileID: fileID
        )
    }

    func testFirstVisitReturnsFirstImage() {
        let images = [item("a.png"), item("b.png")]
        XCTAssertEqual(FolderMemory().preferredImage(in: folder, from: images)?.url, images[0].url)
    }

    func testRemembersLastViewedImage() {
        let memory = FolderMemory()
        let images = [item("a.png"), item("b.png"), item("c.png")]
        memory.remember(images[1], in: folder, images: images)

        XCTAssertEqual(memory.preferredImage(in: folder, from: images)?.url, images[1].url)
    }

    func testFollowsRenameByFileID() {
        let memory = FolderMemory()
        let id = Data([1, 2, 3])
        let old = item("old.png", fileID: id)
        let images = [item("a.png"), old]
        memory.remember(old, in: folder, images: images)

        let renamed = item("new.png", fileID: id)
        let after = [item("a.png"), renamed]
        XCTAssertEqual(memory.preferredImage(in: folder, from: after)?.url, renamed.url)
    }

    func testFallsBackToOriginalIndexWhenRemoved() {
        let memory = FolderMemory()
        let images = [item("a.png"), item("b.png"), item("c.png")]
        memory.remember(images[1], in: folder, images: images)

        // b 被删掉，原索引 1 落到 c
        let after = [item("a.png"), item("c.png")]
        XCTAssertEqual(memory.preferredImage(in: folder, from: after)?.url, after[1].url)
    }

    func testIndexIsClampedToLastImage() {
        let memory = FolderMemory()
        let images = [item("a.png"), item("b.png"), item("c.png")]
        memory.remember(images[2], in: folder, images: images)

        let after = [item("a.png")]
        XCTAssertEqual(memory.preferredImage(in: folder, from: after)?.url, after[0].url)
    }

    func testEmptyFolderReturnsNil() {
        let memory = FolderMemory()
        memory.remember(item("a.png"), in: folder, images: [item("a.png")])
        XCTAssertNil(memory.preferredImage(in: folder, from: []))
    }

    func testFoldersAreIndependent() {
        let memory = FolderMemory()
        let other = URL(fileURLWithPath: "/tmp/other")
        let a = [item("a.png"), item("b.png")]
        memory.remember(a[1], in: folder, images: a)
        memory.remember(a[0], in: other, images: a)

        XCTAssertEqual(memory.preferredImage(in: folder, from: a)?.url, a[1].url)
        XCTAssertEqual(memory.preferredImage(in: other, from: a)?.url, a[0].url)
    }

    func testPersistsAcrossInstances() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FolderMemoryTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("folder-memory.json")
        let images = [item("a.png"), item("b.png")]

        let memory = FolderMemory(fileURL: fileURL, debounce: 0)
        let id = Data([7, 8, 9])
        let selected = item("b.png", fileID: id)
        memory.remember(selected, in: folder, images: [images[0], selected])
        memory.flush()

        let reloaded = FolderMemory(fileURL: fileURL, debounce: 0)
        let renamed = item("renamed.png", fileID: id)
        XCTAssertEqual(
            reloaded.preferredImage(in: folder, from: [images[0], renamed])?.url,
            renamed.url
        )
    }
}
