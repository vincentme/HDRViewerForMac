import Foundation

/// 幻灯片播放顺序。顺序模式按列表顺序循环；随机模式先把当前图放在首位，
/// 其余打乱，一轮结束后重新洗牌，避免每轮顺序完全相同。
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
        if position + 1 < count {
            position += 1
        } else {
            if shuffle {
                let last = order.last
                order.shuffle()
                if count > 1, order.first == last {
                    order.swapAt(0, Int.random(in: 1..<count))
                }
            }
            position = 0
        }
        return current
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
