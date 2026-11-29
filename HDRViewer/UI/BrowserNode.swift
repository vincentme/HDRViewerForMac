import Foundation

/// 侧边栏的树节点：文件夹可展开，图片是叶子。
final class BrowserNode {
    enum Kind {
        case folder(URL)
        case image(ImageItem)
    }

    let kind: Kind
    let title: String
    /// 文件夹下（含深层）的图片数量，用于侧边栏的计数徽标。
    private(set) var imageCount: Int
    private(set) var children: [BrowserNode] = []
    weak var parent: BrowserNode?

    var isFolder: Bool {
        if case .folder = kind { return true }
        return false
    }

    var folderURL: URL? {
        if case .folder(let url) = kind { return url }
        return nil
    }

    var imageItem: ImageItem? {
        if case .image(let item) = kind { return item }
        return nil
    }

    /// 相对根目录的路径，用于记住展开状态；根节点为空串。
    var relativePath: String {
        guard let parent else { return "" }
        let prefix = parent.relativePath
        return prefix.isEmpty ? title : prefix + "/" + title
    }

    init(kind: Kind, title: String, imageCount: Int = 0) {
        self.kind = kind
        self.title = title
        self.imageCount = imageCount
    }

    func addChild(_ node: BrowserNode) {
        node.parent = self
        children.append(node)
    }

    func setImageCount(_ value: Int) {
        imageCount = value
    }

    func sortChildren(by areInIncreasingOrder: (BrowserNode, BrowserNode) -> Bool) {
        children.sort(by: areInIncreasingOrder)
    }

    /// 深度优先收集所有图片节点。
    func collectImages(into result: inout [BrowserNode]) {
        for child in children {
            if child.isFolder {
                child.collectImages(into: &result)
            } else {
                result.append(child)
            }
        }
    }

    /// 该文件夹里的第一张图片：优先本目录直接包含的图片，没有才进子目录。
    ///
    /// 「本目录优先」而不是直接按 DFS 取第一个，是因为点击文件夹时用户期望看到
    /// 的是这个目录自己的内容；只有当它只装着子目录时才顺延到下一层。
    var firstImageNode: BrowserNode? {
        guard isFolder else { return self }
        if let direct = children.first(where: { !$0.isFolder }) {
            return direct
        }
        for child in children where child.isFolder {
            if let image = child.firstImageNode { return image }
        }
        return nil
    }

    /// 从根到当前节点的路径（含自身），用于展开祖先。
    var ancestorsIncludingSelf: [BrowserNode] {
        var chain: [BrowserNode] = []
        var node: BrowserNode? = self
        while let current = node {
            chain.append(current)
            node = current.parent
        }
        return chain.reversed()
    }
}

enum BrowserTreeBuilder {
    /// 把扁平文件列表按 `displayPath` 里的目录层级组装成树。
    /// 排序：文件夹在前、图片在后，各自按名称做本地化比较。
    static func build(items: [ImageItem], root: URL, scope: FolderScope) -> BrowserNode {
        let rootTitle = root.lastPathComponent.isEmpty ? root.path : root.lastPathComponent
        let rootNode = BrowserNode(kind: .folder(root), title: rootTitle)
        var folders: [String: BrowserNode] = ["": rootNode]

        for item in items {
            let components = relativeComponents(for: item, scope: scope)
            guard let fileName = components.last else { continue }

            var parent = rootNode
            var prefix = ""
            for component in components.dropLast() {
                prefix = prefix.isEmpty ? component : prefix + "/" + component
                if let existing = folders[prefix] {
                    parent = existing
                    continue
                }
                let url = root.appendingPathComponent(prefix, isDirectory: true)
                let node = BrowserNode(kind: .folder(url), title: component)
                folders[prefix] = node
                parent.addChild(node)
                parent = node
            }

            parent.addChild(BrowserNode(kind: .image(item), title: fileName))
        }

        sortRecursively(rootNode)
        countImages(rootNode)
        return rootNode
    }

    private static func relativeComponents(for item: ImageItem, scope: FolderScope) -> [String] {
        switch scope {
        case .currentFolder:
            return [item.displayPath]
        case .recursive:
            return item.displayPath.split(separator: "/").map(String.init)
        }
    }

    private static func sortRecursively(_ node: BrowserNode) {
        node.sortChildren { lhs, rhs in
            if lhs.isFolder != rhs.isFolder { return lhs.isFolder }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
        for child in node.children where child.isFolder {
            sortRecursively(child)
        }
    }

    @discardableResult
    private static func countImages(_ node: BrowserNode) -> Int {
        guard node.isFolder else { return 0 }
        var total = 0
        for child in node.children {
            total += child.isFolder ? countImages(child) : 1
        }
        node.setImageCount(total)
        return total
    }
}
