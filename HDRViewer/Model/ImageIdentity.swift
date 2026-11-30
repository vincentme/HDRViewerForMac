import Foundation

/// 图片的稳定身份：优先文件系统 ID（改名 / 移动后不变），拿不到时退回路径。
/// `modificationDate` 表示内容版本，缓存 key 必须把它算进去。
struct ImageIdentity: Hashable {
    let fileID: Data?
    let path: String
    let modificationDate: Date?

    init(fileID: Data?, path: String, modificationDate: Date?) {
        self.fileID = fileID
        self.path = path
        self.modificationDate = modificationDate
    }

    /// 跨改名的文件身份，不含内容版本。缩略图磁盘 key 用这个前缀。
    var storageIdentity: String {
        if let fileID {
            let hex = fileID.map { String(format: "%02x", $0) }.joined()
            return "id:" + hex
        }
        return "path:" + path
    }

    /// 内存缓存 key：文件身份 + 修改时间。
    var cacheKey: String {
        "\(storageIdentity)|\(modificationDate?.timeIntervalSince1970 ?? 0)"
    }
}

extension ImageItem {
    var identity: ImageIdentity {
        ImageIdentity(fileID: fileID, path: url.path, modificationDate: modificationDate)
    }

    /// 同一文件：路径相同，或两边都有文件 ID 且相同（改名 / 移动）。
    func isSameFile(as other: ImageItem) -> Bool {
        if url == other.url { return true }
        if let fileID, let otherFileID = other.fileID, fileID == otherFileID { return true }
        return false
    }

    /// 同一文件且内容未变；用于丢弃过期的解码 / 预览结果。
    func hasSameContent(as other: ImageItem) -> Bool {
        isSameFile(as: other) && modificationDate == other.modificationDate
    }
}
