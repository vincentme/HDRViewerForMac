import Foundation

struct ImageItem: Hashable {
    let url: URL
    let displayPath: String
    let modificationDate: Date?
    /// 文件系统标识（APFS 上是 inode + volume 的不透明值），改名/移动后不变。
    /// 用于跨改名的选中跟随和缩略图缓存键。
    let fileID: Data?
    let creationDate: Date?
    let fileSize: Int64

    init(
        url: URL,
        displayPath: String,
        modificationDate: Date?,
        fileID: Data?,
        creationDate: Date? = nil,
        fileSize: Int64 = 0
    ) {
        self.url = url
        self.displayPath = displayPath
        self.modificationDate = modificationDate
        self.fileID = fileID
        self.creationDate = creationDate
        self.fileSize = fileSize
    }

    /// 列表顺序：按相对路径自然排序，`photo-2` 在 `photo-10` 前。
    static func isOrderedBefore(_ lhs: ImageItem, _ rhs: ImageItem) -> Bool {
        lhs.displayPath.localizedStandardCompare(rhs.displayPath) == .orderedAscending
    }
}
