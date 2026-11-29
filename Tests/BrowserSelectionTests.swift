import XCTest

/// 侧边栏选中语义：点文件夹要把预览跳到它内部的第一张图。
final class BrowserSelectionTests: XCTestCase {
    private let root = URL(fileURLWithPath: "/tmp/tree-root")

    private func item(_ displayPath: String) -> ImageItem {
        ImageItem(
            url: root.appendingPathComponent(displayPath),
            displayPath: displayPath,
            modificationDate: nil,
            fileID: nil
        )
    }

    private func makeController(_ items: [ImageItem]) -> BrowserViewController {
        let controller = BrowserViewController()
        _ = controller.view
        controller.setItems(items, root: root, scope: .recursive)
        return controller
    }

    private func row(of node: BrowserNode, in controller: BrowserViewController) -> Int? {
        (0..<controller.outlineView.numberOfRows).first {
            controller.outlineView.item(atRow: $0) as? BrowserNode === node
        }
    }

    func testSelectingFolderPreviewsItsOwnFirstImage() {
        let controller = makeController([
            item("a.png"),
            item("sub/c.heic"),
            item("sub/nested/d.jxl")
        ])

        var previewed: [String] = []
        controller.onSelect = { previewed.append($0.displayPath) }

        let outline = controller.outlineView
        guard let subRow = (0..<outline.numberOfRows).first(where: {
            (outline.item(atRow: $0) as? BrowserNode)?.title == "sub"
        }) else {
            return XCTFail("找不到 sub 行")
        }

        outline.selectRowIndexes(IndexSet(integer: subRow), byExtendingSelection: false)

        XCTAssertEqual(previewed, ["sub/c.heic"], "应跳到 sub 自己目录里的第一张图，而不是子目录里的")
        XCTAssertEqual(controller.selectedItem?.displayPath, "sub/c.heic")
        XCTAssertEqual(
            (outline.item(atRow: outline.selectedRow) as? BrowserNode)?.title,
            "sub",
            "选中行应停在文件夹上，方便继续折叠/展开"
        )
    }

    func testSelectingFolderWithoutOwnImagesDescends() {
        let controller = makeController([
            item("a.png"),
            item("sub/nested/d.jxl"),
            item("sub/nested/e.heic")
        ])

        var previewed: [String] = []
        controller.onSelect = { previewed.append($0.displayPath) }

        let outline = controller.outlineView
        guard let subRow = (0..<outline.numberOfRows).first(where: {
            (outline.item(atRow: $0) as? BrowserNode)?.title == "sub"
        }) else {
            return XCTFail("找不到 sub 行")
        }

        outline.selectRowIndexes(IndexSet(integer: subRow), byExtendingSelection: false)
        XCTAssertEqual(previewed, ["sub/nested/d.jxl"], "没有直接子图时应顺延到子目录")
    }

    func testSelectingFolderAfterAnotherImageJumpsBackToItsFirst() {
        let controller = makeController([
            item("a.png"),
            item("sub/c.heic"),
            item("sub/nested/d.jxl")
        ])

        var previewed: [String] = []
        controller.onSelect = { previewed.append($0.displayPath) }

        // 先切到根目录里的 a.png，再从 a.png 点回 sub
        controller.select(item: item("a.png"))
        XCTAssertEqual(previewed.last, "a.png")

        let outline = controller.outlineView
        guard let subRow = (0..<outline.numberOfRows).first(where: {
            (outline.item(atRow: $0) as? BrowserNode)?.title == "sub"
        }) else {
            return XCTFail("找不到 sub 行")
        }
        outline.selectRowIndexes(IndexSet(integer: subRow), byExtendingSelection: false)

        XCTAssertEqual(previewed.last, "sub/c.heic")
        XCTAssertEqual(controller.selectedItem?.displayPath, "sub/c.heic")
    }
}
