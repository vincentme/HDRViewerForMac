import Foundation

/// 幻灯片播放顺序。顺序模式按列表顺序循环；随机模式在开始时打乱一次，
/// 之后保持这个乱序循环，保证预取窗口和实际下一张一致。
struct SlideshowPlaylist {
    let items: [ImageItem]
    private(set) var order: [Int]
    private(set) var position: Int
    let shuffle: Bool

    init(items: [ImageItem], startingAt current: ImageItem?, shuffle: Bool) {
        self.items = items
        self.shuffle = shuffle
        let startIndex = current.flatMap { current in
            items.firstIndex { $0.isSameFile(as: current) }
        }

        if shuffle {
            var indices = Array(items.indices)
            if let startIndex {
                indices.removeAll { $0 == startIndex }
                indices.shuffle()
                indices.insert(startIndex, at: 0)
            } else {
                indices.shuffle()
            }
            self.order = indices
            self.position = 0
        } else {
            self.order = Array(items.indices)
            self.position = startIndex ?? 0
        }
    }

    var count: Int { order.count }
    var current: ImageItem? {
        guard order.indices.contains(position) else { return nil }
        return items[order[position]]
    }

    var positionNumber: Int {
        count == 0 ? 0 : position + 1
    }

    @discardableResult
    mutating func advance() -> ImageItem? {
        guard count > 0 else { return nil }
        position = (position + 1) % count
        return current
    }

    /// 不改变当前项，返回下一张。用于切换前检查缓存是否就绪。
    func peekNext() -> ImageItem? {
        guard count > 1 else { return nil }
        return items[order[(position + 1) % count]]
    }

    /// 接下来最多 `limit` 张（不含当前），用于预热解码 / AI HDR。
    func upcoming(limit: Int) -> [ImageItem] {
        guard count > 1, limit > 0 else { return [] }
        let take = min(limit, count - 1)
        return (1...take).map { items[order[(position + $0) % count]] }
    }

    @discardableResult
    mutating func rewind() -> ImageItem? {
        guard count > 0 else { return nil }
        position = position > 0 ? position - 1 : count - 1
        return current
    }

    @discardableResult
    mutating func seek(to item: ImageItem) -> Bool {
        guard let target = order.firstIndex(where: { items[$0].isSameFile(as: item) }) else {
            return false
        }
        position = target
        return true
    }
}
