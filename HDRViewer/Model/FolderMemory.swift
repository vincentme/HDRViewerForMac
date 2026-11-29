import Foundation

/// 每个目录上次查看的图片：切回目录时优先回到那张。
///
/// 目录被删空或图片消失时按「原索引 → 第一张」的顺序兜底；
/// 条目上限 512，避免长时间浏览后无限增长。
final class FolderMemory {
    private struct Entry {
        let item: ImageItem
        let index: Int
    }

    private var entries: [URL: Entry] = [:]
    private var order: [URL] = []
    private let limit = 512

    func remember(_ item: ImageItem, in folder: URL, images: [ImageItem]) {
        let index = images.firstIndex { $0.url == item.url } ?? 0
        entries[folder] = Entry(item: item, index: index)
        order.removeAll { $0 == folder }
        order.append(folder)
        while order.count > limit {
            let evicted = order.removeFirst()
            entries[evicted] = nil
        }
    }

    func preferredImage(in folder: URL, from images: [ImageItem]) -> ImageItem? {
        guard !images.isEmpty else { return nil }
        guard let entry = entries[folder] else { return images[0] }

        if let match = images.first(where: { $0.url == entry.item.url }) {
            return match
        }
        if let fileID = entry.item.fileID,
           let match = images.first(where: { $0.fileID == fileID }) {
            return match
        }

        let index = min(max(entry.index, 0), images.count - 1)
        return images[index]
    }

    func forget(folder: URL) {
        entries[folder] = nil
        order.removeAll { $0 == folder }
    }
}
