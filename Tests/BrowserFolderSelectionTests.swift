import XCTest

/// 目录树选中语义：选了目录就把该目录的直接图片交给胶片条。
final class BrowserFolderSelectionTests: XCTestCase {
    private let root = URL(fileURLWithPath: "/tmp/tree-root")

    private func item(_ displayPath: String) -> ImageItem {
        ImageItem(
            url: root.appendingPathComponent(displayPath),
            displayPath: displayPath,
            modificationDate: nil,
            fileID: nil
        )
    }

    private func makeController() -> BrowserViewController {
        _ = AppKitBootstrap.application
        let controller = BrowserViewController()
        _ = controller.view
        return controller
    }

    func testInitialSelectionIsRootWithItsDirectImages() {
        let controller = makeController()
        var received: [(URL, [String], Int)] = []
        controller.onSelectFolder = { url, images, total in
            received.append((url, images.map(\.displayPath), total))
        }

        controller.setItems(
            [
                item("a.png"),
                item("b.jpg"),
                item("sub/c.heic"),
                item("sub/nested/d.jxl"),
                item("sub2/e.gif")
            ],
            root: root
        )

        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(received[0].0, root)
        XCTAssertEqual(received[0].1, ["a.png", "b.jpg"], "根目录只交出自己的图")
        XCTAssertEqual(received[0].2, 5, "第三项是含子目录总数")

        // 根行可见，根展开后是 sub / sub2，树里没有图片行
        XCTAssertEqual(controller.outlineView.numberOfRows, 3)
        XCTAssertEqual((controller.outlineView.item(atRow: 0) as? BrowserNode)?.title, "tree-root")
    }

    func testSelectingFolderEmitsItsDirectImages() {
        let controller = makeController()
        var received: [(URL, [String], Int)] = []
        controller.onSelectFolder = { url, images, total in
            received.append((url, images.map(\.displayPath), total))
        }

        controller.setItems(
            [
                item("a.png"),
                item("sub/c.heic"),
                item("sub/nested/d.jxl"),
                item("sub2/e.gif")
            ],
            root: root
        )

        controller.selectFolder(at: root.appendingPathComponent("sub", isDirectory: true))

        let last = received.last
        XCTAssertEqual(last?.0, root.appendingPathComponent("sub", isDirectory: true))
        XCTAssertEqual(last?.1, ["sub/c.heic"], "sub 自己的图，不含 nested")
        XCTAssertEqual(last?.2, 2, "sub 含子目录共 2 张")
        XCTAssertEqual(controller.selectedFolderURL, root.appendingPathComponent("sub", isDirectory: true))

        // 选中目录只展开祖先，不强行展开目录自身
        XCTAssertEqual(controller.outlineView.numberOfRows, 3)
    }

    func testSubtreeImagesIncludeDescendantsDepthFirst() {
        let controller = makeController()
        controller.setItems(
            [
                item("a.png"),
                item("b.jpg"),
                item("sub/c.heic"),
                item("sub/nested/d.jxl"),
                item("sub2/e.gif")
            ],
            root: root
        )

        XCTAssertEqual(
            controller.imagesInSubtree(of: root).map(\.displayPath),
            ["a.png", "b.jpg", "sub/c.heic", "sub/nested/d.jxl", "sub2/e.gif"]
        )
        XCTAssertEqual(
            controller.imagesInSubtree(of: root.appendingPathComponent("sub", isDirectory: true))
                .map(\.displayPath),
            ["sub/c.heic", "sub/nested/d.jxl"]
        )
    }

    func testChangingRootResetsSelectionToNewRoot() {
        let controller = makeController()
        var received: [String] = []
        controller.onSelectFolder = { url, _, _ in
            received.append(url.lastPathComponent)
        }

        controller.setItems([item("a.png"), item("sub/c.heic")], root: root)
        controller.selectFolder(at: root.appendingPathComponent("sub", isDirectory: true))

        let otherRoot = URL(fileURLWithPath: "/tmp/other-root")
        controller.setItems(
            [ImageItem(url: otherRoot.appendingPathComponent("x.png"), displayPath: "x.png",
                       modificationDate: nil, fileID: nil)],
            root: otherRoot
        )

        XCTAssertEqual(received, ["tree-root", "sub", "other-root"], "换根目录后回到新根")
        XCTAssertEqual(controller.selectedFolderURL, otherRoot)
    }

    func testTreeSelectionStaysSingle() {
        let controller = makeController()
        controller.setItems(
            [item("a.png"), item("sub/c.heic"), item("sub2/e.gif")],
            root: root
        )

        let outline = controller.outlineView
        XCTAssertGreaterThanOrEqual(outline.numberOfRows, 2)

        outline.selectRowIndexes(IndexSet(0..<outline.numberOfRows), byExtendingSelection: false)
        XCTAssertEqual(outline.selectedRowIndexes.count, 1, "程序化多选也要收敛为单选")

        outline.selectAll(nil)
        XCTAssertEqual(outline.selectedRowIndexes.count, 1, "Cmd+A 不能多选")
    }
}

/// 增量应用：文件内容变化（同路径、新 mtime）也必须替换列表项，
/// 否则缩略图和查看器会一直命中旧缓存。
final class BrowserApplyDiffTests: XCTestCase {
    private let root = URL(fileURLWithPath: "/tmp/apply-diff-root")

    private func item(_ displayPath: String, modified: TimeInterval) -> ImageItem {
        ImageItem(
            url: root.appendingPathComponent(displayPath),
            displayPath: displayPath,
            modificationDate: Date(timeIntervalSince1970: modified),
            fileID: nil
        )
    }

    private func makeController() -> BrowserViewController {
        _ = AppKitBootstrap.application
        let controller = BrowserViewController()
        _ = controller.view
        return controller
    }

    func testContentOnlyChangeReplacesItems() {
        let controller = makeController()
        let a = item("a.jpg", modified: 100)
        let b = item("b.jpg", modified: 100)
        controller.setItems([a, b], root: root)

        let updated = item("a.jpg", modified: 200)
        XCTAssertTrue(controller.applyDiff([updated, b], changedURLs: [a.url], root: root))
        XCTAssertEqual(controller.allItems, [updated, b])
        XCTAssertEqual(controller.allItems.first?.modificationDate, updated.modificationDate)
    }

    func testUnchangedDiffIsIgnored() {
        let controller = makeController()
        let a = item("a.jpg", modified: 100)
        controller.setItems([a], root: root)

        XCTAssertFalse(controller.applyDiff([a], changedURLs: [], root: root))
    }

    func testStructureChangeAppliesWithoutChangedURLs() {
        let controller = makeController()
        let a = item("a.jpg", modified: 100)
        controller.setItems([a], root: root)

        let added = item("b.jpg", modified: 100)
        XCTAssertTrue(controller.applyDiff([a, added], changedURLs: [], root: root))
        XCTAssertEqual(controller.allItems, [a, added])
    }
}
