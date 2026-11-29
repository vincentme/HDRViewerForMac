import XCTest

/// 侧边栏树：扁平文件列表按目录层级组装成可折叠结构。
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

    func testRecursiveTreeGroupsByFolder() {
        let items = [
            item("a.png"),
            item("b.jpg"),
            item("sub/c.heic"),
            item("sub/nested/d.jxl"),
            item("sub2/e.gif")
        ]

        let rootNode = BrowserTreeBuilder.build(items: items, root: root, scope: .recursive)

        XCTAssertTrue(rootNode.isFolder)
        // 文件夹在前、图片在后
        XCTAssertEqual(rootNode.children.map(\.title), ["sub", "sub2", "a.png", "b.jpg"])
        XCTAssertEqual(rootNode.imageCount, 5)

        let sub = rootNode.children[0]
        XCTAssertEqual(sub.imageCount, 2)
        XCTAssertEqual(sub.children.map(\.title), ["nested", "c.heic"])
        XCTAssertEqual(sub.children[0].relativePath, "sub/nested")

        let nested = sub.children[0]
        XCTAssertEqual(nested.imageCount, 1)
        XCTAssertEqual(nested.children.first?.imageItem?.displayPath, "sub/nested/d.jxl")

        XCTAssertEqual(rootNode.children[1].imageCount, 1)
    }

    func testCurrentFolderModeIsFlat() {
        // 当前文件夹模式下 displayPath 只有文件名，子目录里的图不会出现在结果里
        let items = [item("a.png"), item("b.jpg")]
        let rootNode = BrowserTreeBuilder.build(items: items, root: root, scope: .currentFolder)

        XCTAssertEqual(rootNode.children.count, 2)
        XCTAssertEqual(rootNode.children.map(\.title), ["a.png", "b.jpg"])
        XCTAssertTrue(rootNode.children.allSatisfy { !$0.isFolder })
        XCTAssertEqual(rootNode.imageCount, 2)
    }

    func testCollectImagesUsesDepthFirstOrder() {
        let items = [
            item("a.png"),
            item("sub/c.heic"),
            item("sub/nested/d.jxl")
        ]
        let rootNode = BrowserTreeBuilder.build(items: items, root: root, scope: .recursive)

        var images: [BrowserNode] = []
        rootNode.collectImages(into: &images)
        // 每层都是文件夹在前，所以先进 sub/nested，再回到 sub 自己的图
        XCTAssertEqual(
            images.compactMap { $0.imageItem?.displayPath },
            ["sub/nested/d.jxl", "sub/c.heic", "a.png"]
        )
    }

    func testFirstImageNodePrefersImagesInTheFolder() {
        let items = [
            item("sub/c.heic"),
            item("sub/nested/d.jxl"),
            item("sub2/e.gif")
        ]
        let rootNode = BrowserTreeBuilder.build(items: items, root: root, scope: .recursive)

        // sub 自己有一张 c.heic，就不该跳到 sub/nested
        let sub = rootNode.children[0]
        XCTAssertEqual(sub.firstImageNode?.imageItem?.displayPath, "sub/c.heic")

        // 只有子目录时顺延到下一层
        let nested = sub.children[0]
        XCTAssertEqual(nested.firstImageNode?.imageItem?.displayPath, "sub/nested/d.jxl")

        XCTAssertEqual(rootNode.firstImageNode?.imageItem?.displayPath, "sub/c.heic")
        XCTAssertTrue(nested.children.first?.firstImageNode === nested.children.first)
    }

    func testFirstImageNodeOnImageIsSelf() {
        let items = [item("a.png")]
        let node = BrowserTreeBuilder.build(items: items, root: root, scope: .currentFolder).children[0]
        XCTAssertTrue(node.firstImageNode === node)
    }

    func testAncestorsChain() {
        let items = [item("sub/nested/d.jxl")]
        let rootNode = BrowserTreeBuilder.build(items: items, root: root, scope: .recursive)
        let nested = rootNode.children[0].children[0]
        let chain = nested.ancestorsIncludingSelf

        XCTAssertEqual(chain.count, 3, "根 → sub → nested")
        XCTAssertTrue(chain.first === rootNode)
        XCTAssertEqual(chain.map(\.title), ["tree-root", "sub", "nested"])
    }
}
