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
    /// 相对根目录的路径，用于记住展开与选中；根节点为空串。
    /// 挂到父节点时一次算好，避免每次访问都递归拼接字符串。
    private(set) var relativePath: String

    var isRoot: Bool { parent == nil }

    init(folderURL: URL, title: String, relativePath: String = "") {
        self.folderURL = folderURL
        self.title = title
        self.relativePath = relativePath
    }

    func addChild(_ node: BrowserNode) {
        node.parent = self
        if node.relativePath.isEmpty {
            node.relativePath = relativePath.isEmpty ? node.title : relativePath + "/" + node.title
        }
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
    /// 树的最大层级（根为 0），侧栏按它算列宽补偿，不必逐行读 level。
    let maxDepth: Int
}

enum BrowserTreeBuilder {
    /// 把扁平文件列表组装成「只含文件夹」的树，并按目录归集直接图片。
    /// 排序：同一层按名称本地化比较，与 Finder 一致。
    static func build(items: [ImageItem], root: URL) -> FolderTree {
        let rootTitle = root.lastPathComponent.isEmpty ? root.path : root.lastPathComponent
        let rootNode = BrowserNode(folderURL: root, title: rootTitle)
        var nodes: [String: BrowserNode] = ["": rootNode]
        var direct: [URL: [ImageItem]] = [root: []]
        var maxDepth = 0

        for item in items {
            let components = item.displayPath.split(separator: "/").map(String.init)
            guard components.last != nil else { continue }

            var parent = rootNode
            var prefix = ""
            var depth = 0
            for component in components.dropLast() {
                prefix = prefix.isEmpty ? component : prefix + "/" + component
                depth += 1
                if let existing = nodes[prefix] {
                    parent = existing
                    continue
                }
                maxDepth = max(maxDepth, depth)
                let url = root.appendingPathComponent(prefix, isDirectory: true)
                let node = BrowserNode(folderURL: url, title: component, relativePath: prefix)
                nodes[prefix] = node
                parent.addChild(node)
                parent = node
                direct[url] = []
            }

            direct[parent.folderURL, default: []].append(item)
        }

        // 扫描结果已按同一比较器全局排序，各目录的子序列通常天然有序；
        // 只在确实乱序时才排序，省掉大目录的分组重排。
        for (url, images) in direct where !isSorted(images) {
            direct[url] = images.sorted(by: ImageItem.isOrderedBefore)
        }

        sortRecursively(rootNode)
        countImages(rootNode, direct: direct)
        return FolderTree(rootNode: rootNode, directImages: direct, maxDepth: maxDepth)
    }

    private static func isSorted(_ items: [ImageItem]) -> Bool {
        guard items.count > 1 else { return true }
        for index in 1..<items.count where ImageItem.isOrderedBefore(items[index], items[index - 1]) {
            return false
        }
        return true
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
