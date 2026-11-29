import Foundation

/// 侧边栏的目录节点。第 2 期起树里只保留文件夹，图片统一显示在胶片条。
final class BrowserNode {
    let folderURL: URL
    let title: String
    /// 本目录直接包含的图片数，与胶片条里的数量一致。
    private(set) var imageCount: Int = 0
    /// 含子目录的图片总数，用于空状态提示。
    private(set) var descendantCount: Int = 0
    private(set) var children: [BrowserNode] = []
    weak var parent: BrowserNode?

    var isRoot: Bool { parent == nil }

    /// 相对根目录的路径，用于记住展开与选中；根节点为空串。
    var relativePath: String {
        guard let parent else { return "" }
        let prefix = parent.relativePath
        return prefix.isEmpty ? title : prefix + "/" + title
    }

    init(folderURL: URL, title: String) {
        self.folderURL = folderURL
        self.title = title
    }

    func addChild(_ node: BrowserNode) {
        node.parent = self
        children.append(node)
    }

    func setCounts(direct: Int, descendant: Int) {
        imageCount = direct
        descendantCount = descendant
    }

    func sortChildren(by areInIncreasingOrder: (BrowserNode, BrowserNode) -> Bool) {
        children.sort(by: areInIncreasingOrder)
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

/// 一次扫描得到的目录树，以及每个目录直接包含的图片。
struct FolderTree {
    let rootNode: BrowserNode
    /// key 是目录 URL，value 是该目录自己的图片（不含子目录），按文件名排序。
    let directImages: [URL: [ImageItem]]
}

enum BrowserTreeBuilder {
    /// 把扁平文件列表组装成「只含文件夹」的树，并按目录归集直接图片。
    /// 排序：同一层按名称本地化比较，与 Finder 一致。
    static func build(items: [ImageItem], root: URL, scope: FolderScope) -> FolderTree {
        let rootTitle = root.lastPathComponent.isEmpty ? root.path : root.lastPathComponent
        let rootNode = BrowserNode(folderURL: root, title: rootTitle)
        var nodes: [String: BrowserNode] = ["": rootNode]
        var direct: [URL: [ImageItem]] = [root: []]

        for item in items {
            let components = relativeComponents(for: item, scope: scope)
            guard components.last != nil else { continue }

            var parent = rootNode
            var prefix = ""
            for component in components.dropLast() {
                prefix = prefix.isEmpty ? component : prefix + "/" + component
                if let existing = nodes[prefix] {
                    parent = existing
                    continue
                }
                let url = root.appendingPathComponent(prefix, isDirectory: true)
                let node = BrowserNode(folderURL: url, title: component)
                nodes[prefix] = node
                parent.addChild(node)
                parent = node
                direct[url] = []
            }

            direct[parent.folderURL, default: []].append(item)
        }

        for (url, images) in direct {
            direct[url] = images.sorted {
                $0.displayPath.localizedStandardCompare($1.displayPath) == .orderedAscending
            }
        }

        sortRecursively(rootNode)
        countImages(rootNode, direct: direct)
        return FolderTree(rootNode: rootNode, directImages: direct)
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
            lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
        for child in node.children {
            sortRecursively(child)
        }
    }

    /// 写入「本目录张数」与「含子目录张数」，返回子树图片总数。
    @discardableResult
    private static func countImages(_ node: BrowserNode, direct: [URL: [ImageItem]]) -> Int {
        let own = direct[node.folderURL]?.count ?? 0
        var subtree = own
        for child in node.children {
            subtree += countImages(child, direct: direct)
        }
        node.setCounts(direct: own, descendant: subtree)
        return subtree
    }
}
