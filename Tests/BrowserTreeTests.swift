import XCTest

/// 侧边栏树：扁平文件列表组装成「只含文件夹」的树，并按目录归集直接图片。
final class BrowserTreeTests: XCTestCase {
    private let root = URL(fileURLWithPath: "/tmp/tree-root")

    private func item(_ displayPath: String) -> ImageItem {
        ImageItem(
            url: root.appendingPathComponent(displayPath),
            displayPath: displayPath,
            modificationDate: nil,
            fileID: nil
        )
    }

    private func sampleItems() -> [ImageItem] {
        [
            item("a.png"),
            item("b.jpg"),
            item("sub/c.heic"),
            item("sub/nested/d.jxl"),
            item("sub2/e.gif")
        ]
    }

    func testRecursiveTreeContainsOnlyFolders() {
        let tree = BrowserTreeBuilder.build(items: sampleItems(), root: root, scope: .recursive)
        let rootNode = tree.rootNode

        XCTAssertEqual(rootNode.title, "tree-root")
        XCTAssertEqual(rootNode.children.map(\.title), ["sub", "sub2"])
        XCTAssertTrue(rootNode.children.allSatisfy { !$0.title.hasSuffix(".png") })
        XCTAssertEqual(rootNode.imageCount, 2, "本目录 2 张")
        XCTAssertEqual(rootNode.descendantCount, 5, "含子目录共 5 张")

        let sub = rootNode.children[0]
        XCTAssertEqual(sub.imageCount, 1)
        XCTAssertEqual(sub.descendantCount, 2)
        XCTAssertEqual(sub.children.map(\.title), ["nested"])
        XCTAssertEqual(sub.children[0].imageCount, 1)
        XCTAssertEqual(sub.children[0].relativePath, "sub/nested")

        XCTAssertEqual(rootNode.children[1].imageCount, 1)
    }

    func testDirectImagesAreGroupedAndSorted() {
        let items = [item("b.png"), item("a.png"), item("sub/c.heic"), item("sub/nested/d.jxl")]
        let tree = BrowserTreeBuilder.build(items: items, root: root, scope: .recursive)

        XCTAssertEqual(tree.directImages[root]?.map(\.displayPath), ["a.png", "b.png"])
        let subURL = root.appendingPathComponent("sub", isDirectory: true)
        XCTAssertEqual(tree.directImages[subURL]?.map(\.displayPath), ["sub/c.heic"])
        let nestedURL = root.appendingPathComponent("sub/nested", isDirectory: true)
        XCTAssertEqual(tree.directImages[nestedURL]?.map(\.displayPath), ["sub/nested/d.jxl"])
    }

    func testCurrentFolderScopeHasOnlyRoot() {
        let items = [item("a.png"), item("b.jpg")]
        let tree = BrowserTreeBuilder.build(items: items, root: root, scope: .currentFolder)

        XCTAssertTrue(tree.rootNode.children.isEmpty)
        XCTAssertEqual(tree.rootNode.imageCount, 2)
        XCTAssertEqual(tree.rootNode.descendantCount, 2)
        XCTAssertEqual(tree.directImages[root]?.count, 2)
    }

    func testFolderWithoutDirectImagesStillCountsDescendants() {
        let tree = BrowserTreeBuilder.build(
            items: [item("sub/nested/d.jxl")],
            root: root,
            scope: .recursive
        )

        XCTAssertEqual(tree.rootNode.imageCount, 0)
        XCTAssertEqual(tree.rootNode.descendantCount, 1)

        let sub = tree.rootNode.children[0]
        XCTAssertEqual(sub.imageCount, 0)
        XCTAssertEqual(sub.descendantCount, 1)
    }

    func testAncestorsChain() {
        let tree = BrowserTreeBuilder.build(items: [item("sub/nested/d.jxl")], root: root, scope: .recursive)
        let nested = tree.rootNode.children[0].children[0]
        let chain = nested.ancestorsIncludingSelf

        XCTAssertEqual(chain.count, 3, "根 → sub → nested")
        XCTAssertTrue(chain.first === tree.rootNode)
        XCTAssertEqual(chain.map(\.title), ["tree-root", "sub", "nested"])
    }
}
