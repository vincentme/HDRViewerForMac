import CryptoKit
import Foundation

/// 目录扫描结果的持久化索引。
///
/// 冷启动打开大目录时先按上次的索引构建列表，随后后台全量扫描校正；
/// 结果指纹一致时上层不会重建目录树与网格。索引只是加速提示，任何解码
/// 失败、版本不符或根目录不匹配都安全回退到全量扫描。
final class ScanIndexStore {
    struct Snapshot {
        let root: URL
        let items: [ImageItem]
        let directories: [String: DirectoryStamp]
    }

    private struct Payload: Codable {
        var version: Int
        var rootPath: String
        var savedAt: Date
        var items: [ItemRecord]
        var directories: [DirectoryRecord]
    }

    private struct ItemRecord: Codable {
        var path: String
        var fileID: Data?
        var modified: Date?
        var created: Date?
        var size: Int64
    }

    private struct DirectoryRecord: Codable {
        var path: String
        var fileID: Data?
        var modified: Date?
    }

    private static let version = 1
    /// 条目上限：超过后不再写索引，避免异常目录产生超大文件。
    private static let maxItems = 200_000
    private static let maxDirectories = 50_000
    /// 最多保留的根目录索引数量，超出按写入时间淘汰。
    private static let maxIndexFiles = 8
    private static let debounce: TimeInterval = 1.5

    private let directory: URL
    private let queue = DispatchQueue(label: "com.yunlu.HDRViewer.scanIndex", qos: .utility)
    private var pendingWrite: DispatchWorkItem?

    init(directory: URL = ScanIndexStore.defaultDirectoryURL()) {
        self.directory = directory
    }

    /// 同步读取指定根目录的索引；不可用时返回 nil。
    func snapshot(for root: URL) -> Snapshot? {
        readSnapshot(for: root)
    }

    /// 后台读取指定根目录的索引，主线程回调；避免大索引阻塞首帧。
    func loadSnapshot(for root: URL, completion: @escaping (Snapshot?) -> Void) {
        queue.async {
            let snapshot = self.readSnapshot(for: root)
            DispatchQueue.main.async {
                completion(snapshot)
            }
        }
    }

    private func readSnapshot(for root: URL) -> Snapshot? {
        let canonicalRoot = FolderScanner.canonicalRoot(root)
        let keyPath = root.standardizedFileURL.path
        guard let data = try? Data(contentsOf: fileURL(forKeyPath: keyPath)),
              let payload = try? PropertyListDecoder().decode(Payload.self, from: data),
              payload.version == Self.version,
              payload.rootPath == canonicalRoot.path,
              payload.items.count <= Self.maxItems
        else { return nil }

        let rootPath = canonicalRoot.path
        let items = payload.items.map { record in
            ImageItem(
                url: canonicalRoot.appendingPathComponent(record.path),
                displayPath: record.path,
                modificationDate: record.modified,
                fileID: record.fileID,
                creationDate: record.created,
                fileSize: record.size
            )
        }

        var directories: [String: DirectoryStamp] = [:]
        directories.reserveCapacity(payload.directories.count)
        for record in payload.directories {
            let path = record.path.isEmpty ? rootPath : rootPath + "/" + record.path
            directories[path] = DirectoryStamp(
                fileID: record.fileID,
                modificationDate: record.modified
            )
        }

        return Snapshot(root: canonicalRoot, items: items, directories: directories)
    }

    /// 根目录被删除或权限失效时清掉对应索引，避免下次继续用陈旧列表。
    func remove(for root: URL) {
        let url = fileURL(forKeyPath: root.standardizedFileURL.path)
        queue.async {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// 索引目录当前占用，主线程回调。
    func size(completion: @escaping (Int64) -> Void) {
        queue.async {
            let total = Self.directorySize(self.directory)
            DispatchQueue.main.async {
                completion(total)
            }
        }
    }

    /// 清空所有索引，回调返回释放的字节数。
    func removeAll(completion: ((Int64) -> Void)? = nil) {
        queue.async {
            let fileManager = FileManager.default
            var released: Int64 = 0
            if let enumerator = fileManager.enumerator(
                at: self.directory,
                includingPropertiesForKeys: [.fileSizeKey],
                options: [.skipsHiddenFiles]
            ) {
                for case let url as URL in enumerator {
                    let size = Int64(
                        (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                    )
                    if (try? fileManager.removeItem(at: url)) != nil {
                        released += size
                    }
                }
            }
            self.pendingWrite?.cancel()
            DispatchQueue.main.async {
                completion?(released)
            }
        }
    }

    private static func directorySize(_ directory: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }

    /// 后台 debounce 写盘；目录条目过多时直接放弃，交给下次全量扫描。
    func scheduleSave(root: URL, items: [ImageItem], directories: [String: DirectoryStamp]) {
        guard items.count <= Self.maxItems, directories.count <= Self.maxDirectories else { return }

        let keyPath = root.standardizedFileURL.path
        queue.async { [weak self] in
            guard let self else { return }
            self.pendingWrite?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.save(root: root, items: items, directories: directories)
            }
            self.pendingWrite = work
            self.queue.asyncAfter(deadline: .now() + Self.debounce, execute: work)
        }
    }

    /// 同步写盘：debounce 到期与测试都走这里。
    func save(root: URL, items: [ImageItem], directories: [String: DirectoryStamp]) {
        let canonicalRoot = FolderScanner.canonicalRoot(root)
        let keyPath = root.standardizedFileURL.path
        let rootPath = canonicalRoot.path
        let standardizedPath = root.standardizedFileURL.path
        // 目录表可能以 canonical 或 standardized 路径为前缀（调用方不同），两种都接受。
        let prefixes = ["\(rootPath)/", "\(standardizedPath)/"]
        let itemRecords = items.map { item in
            ItemRecord(
                path: item.displayPath,
                fileID: item.fileID,
                modified: item.modificationDate,
                created: item.creationDate,
                size: item.fileSize
            )
        }
        let directoryRecords: [DirectoryRecord] = directories.compactMap { path, stamp in
            let relative: String
            if path == rootPath || path == standardizedPath {
                relative = ""
            } else if let prefix = prefixes.first(where: { path.hasPrefix($0) }) {
                relative = String(path.dropFirst(prefix.count))
            } else {
                return nil
            }
            return DirectoryRecord(
                path: relative,
                fileID: stamp.fileID,
                modified: stamp.modificationDate
            )
        }
        let payload = Payload(
            version: Self.version,
            rootPath: rootPath,
            savedAt: Date(),
            items: itemRecords,
            directories: directoryRecords
        )

        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let data = try encoder.encode(payload)
            try data.write(to: fileURL(forKeyPath: keyPath), options: .atomic)
            evictOldIndexes()
        } catch {
            NSLog("[HDRViewer] scan index write failed: \(error.localizedDescription)")
        }
    }

    // MARK: - 内部

    private func evictOldIndexes() {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else { return }

        guard urls.count > Self.maxIndexFiles else { return }
        let sorted = urls.sorted { lhs, rhs in
            let left = (try? lhs.resourceValues(forKeys: keys))?.contentModificationDate ?? .distantPast
            let right = (try? rhs.resourceValues(forKeys: keys))?.contentModificationDate ?? .distantPast
            return left < right
        }
        for url in sorted.prefix(urls.count - Self.maxIndexFiles) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func fileURL(forKeyPath path: String) -> URL {
        let digest = SHA256.hash(data: Data(path.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return directory
            .appendingPathComponent("scan-index-" + digest)
            .appendingPathExtension("plist")
    }

    static func defaultDirectoryURL() -> URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("HDRViewer", isDirectory: true)
            .appendingPathComponent("ScanIndex", isDirectory: true)
    }
}
