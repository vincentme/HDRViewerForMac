import Foundation

struct FolderMergeResult: Equatable {
    let items: [ImageItem]
    let changedURLs: Set<URL>
}

/// 把 FSEvents 的增量结果合并进当前图片列表。纯函数，便于单元测试。
enum FolderItemMerger {
    static func merge(_ diff: FolderDiff, into currentItems: [ImageItem]) -> FolderMergeResult {
        guard !diff.removals.isEmpty
            || !diff.removedDirectoryPrefixes.isEmpty
            || !diff.moves.isEmpty
            || !diff.upserts.isEmpty
        else {
            return FolderMergeResult(items: currentItems, changedURLs: [])
        }

        var itemsByURL = Dictionary(
            currentItems.map { ($0.url, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        // 目录改名：按前缀迁移已有项，内容和缩略图都沿用。
        for move in diff.moves {
            let fromPrefix = move.fromPath + "/"
            let toPrefix = move.toPath + "/"
            for (url, item) in itemsByURL.filter({ $0.key.path.hasPrefix(fromPrefix) }) {
                let suffix = String(url.path.dropFirst(fromPrefix.count))
                let newURL = URL(fileURLWithPath: toPrefix + suffix)
                let displayPath = move.displayPrefix.isEmpty
                    ? newURL.lastPathComponent
                    : move.displayPrefix + "/" + suffix
                itemsByURL.removeValue(forKey: url)
                itemsByURL[newURL] = ImageItem(
                    url: newURL,
                    displayPath: displayPath,
                    modificationDate: item.modificationDate,
                    fileID: item.fileID,
                    creationDate: item.creationDate,
                    fileSize: item.fileSize
                )
            }
        }

        for url in diff.removals {
            itemsByURL.removeValue(forKey: url)
        }
        if !diff.removedDirectoryPrefixes.isEmpty {
            itemsByURL = itemsByURL.filter { entry in
                !diff.removedDirectoryPrefixes.contains { entry.key.path.hasPrefix($0 + "/") }
            }
        }

        var changedURLs = Set<URL>()
        for item in diff.upserts {
            if let old = itemsByURL[item.url], old != item {
                changedURLs.insert(item.url)
            }
            itemsByURL[item.url] = item
        }

        let items = itemsByURL.values.sorted(by: ImageItem.isOrderedBefore)
        return FolderMergeResult(items: items, changedURLs: changedURLs)
    }
}
