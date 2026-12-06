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

        // 目录改名要重写已有项的前缀，按 URL 重排更简单；其余情况保持
        // 现有顺序做增量合并，避免每批事件都全量 ICU 排序。
        if diff.moves.isEmpty {
            return mergeIncrementally(diff, into: currentItems)
        }
        return mergeByRebuild(diff, into: currentItems)
    }

    /// 逐项过滤 + 一次归并插入：O(n + k log k)，列表越大收益越明显。
    private static func mergeIncrementally(
        _ diff: FolderDiff,
        into currentItems: [ImageItem]
    ) -> FolderMergeResult {
        var upsertsByURL: [URL: ImageItem] = [:]
        for item in diff.upserts {
            upsertsByURL[item.url] = item
        }
        let prefixes = diff.removedDirectoryPrefixes.map { $0 + "/" }
        var changedURLs = Set<URL>()
        var survivors: [ImageItem] = []
        survivors.reserveCapacity(currentItems.count)

        for item in currentItems {
            if let replacement = upsertsByURL.removeValue(forKey: item.url) {
                if replacement != item {
                    changedURLs.insert(item.url)
                }
                survivors.append(replacement)
                continue
            }
            if diff.removals.contains(item.url) { continue }
            if prefixes.contains(where: { item.url.path.hasPrefix($0) }) { continue }
            survivors.append(item)
        }

        guard !upsertsByURL.isEmpty else {
            return FolderMergeResult(items: survivors, changedURLs: changedURLs)
        }

        let additions = upsertsByURL.values.sorted(by: ImageItem.isOrderedBefore)
        var merged: [ImageItem] = []
        merged.reserveCapacity(survivors.count + additions.count)
        var index = 0
        for addition in additions {
            while index < survivors.count,
                  ImageItem.isOrderedBefore(survivors[index], addition) {
                merged.append(survivors[index])
                index += 1
            }
            merged.append(addition)
        }
        merged.append(contentsOf: survivors[index...])
        return FolderMergeResult(items: merged, changedURLs: changedURLs)
    }

    /// 目录改名（以及极端混合变更）的兜底：按 URL 建表后整体重排。
    private static func mergeByRebuild(
        _ diff: FolderDiff,
        into currentItems: [ImageItem]
    ) -> FolderMergeResult {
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
