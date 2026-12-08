import Foundation

final class ScanTask {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

/// 目录的轻量身份：`fileID` 用于识别改名，`modificationDate` 用于判断
/// 子项是否可能变化（目录 mtime 只在增删改名时才更新）。
struct DirectoryStamp: Equatable {
    let fileID: Data?
    let modificationDate: Date?
}

struct ScanResult {
    let items: [ImageItem]
    let skippedCount: Int
    /// 列表内容指纹：文件数 + 逐项 (displayPath, mtime, size, fileID) 的滚动哈希。
    /// 全量重扫结果与当前列表指纹一致时，调用方可以跳过整棵树与网格的重建。
    let fingerprint: UInt64
    /// 各目录的 fileID / mtime，用于持久化扫描索引与增量过滤。
    let directories: [String: DirectoryStamp]

    init(
        items: [ImageItem],
        skippedCount: Int,
        fingerprint: UInt64? = nil,
        directories: [String: DirectoryStamp] = [:]
    ) {
        self.items = items
        self.skippedCount = skippedCount
        self.fingerprint = fingerprint ?? FolderScanner.fingerprint(of: items)
        self.directories = directories
    }
}

final class FolderScanner {
    private let queue = DispatchQueue(label: "com.yunlu.HDRViewer.scan", qos: .userInitiated)
    private let resourceKeys: Set<URLResourceKey> = [
        .isRegularFileKey,
        .isDirectoryKey,
        .isSymbolicLinkKey,
        .contentModificationDateKey,
        .creationDateKey,
        .fileSizeKey,
        .fileResourceIdentifierKey
    ]

    /// 当前列表里各目录的文件系统标识与 mtime；只在 queue 上访问。
    private var directoryStamps: [String: DirectoryStamp] = [:]
    private var directoryRootPath: String?

    func scan(root: URL, completion: @escaping (ScanResult) -> Void) -> ScanTask {
        let task = ScanTask()

        queue.async {
            let rootURL = Self.canonicalRoot(root)
            let rootPath = rootURL.path
            let keys = self.resourceKeys
            var items: [ImageItem] = []
            var stamps: [String: DirectoryStamp] = [:]
            var skipped = 0

            let fileManager = FileManager.default

            let rootValues = try? rootURL.resourceValues(forKeys: keys)
            stamps[rootPath] = DirectoryStamp(
                fileID: rootValues?.fileResourceIdentifier as? Data,
                modificationDate: rootValues?.contentModificationDate
            )

            let enumerator = fileManager.enumerator(
                at: rootURL,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { _, _ in
                    skipped += 1
                    return true
                }
            )

            while let url = enumerator?.nextObject() as? URL {
                if task.isCancelled { break }

                guard let values = try? url.resourceValues(forKeys: keys) else { continue }

                if values.isSymbolicLink == true {
                    enumerator?.skipDescendants()
                    continue
                }

                if values.isDirectory == true {
                    stamps[url.path] = DirectoryStamp(
                        fileID: values.fileResourceIdentifier as? Data,
                        modificationDate: values.contentModificationDate
                    )
                    continue
                }

                if let item = self.makeItem(for: url, values: values, rootPath: rootPath) {
                    items.append(item)
                }
            }

            items.sort(by: Self.isOrderedBefore)

            guard !task.isCancelled else { return }

            self.directoryStamps = stamps
            self.directoryRootPath = rootPath

            let result = ScanResult(
                items: items,
                skippedCount: skipped,
                fingerprint: Self.fingerprint(of: items),
                directories: stamps
            )
            DispatchQueue.main.async {
                completion(result)
            }
        }

        return task
    }

    /// 取一份目录 stamp 快照（在扫描队列读取，主线程回调），增量更新后写索引用。
    func currentDirectoryStamps(completion: @escaping ([String: DirectoryStamp]) -> Void) {
        queue.async {
            let stamps = self.directoryStamps
            DispatchQueue.main.async {
                completion(stamps)
            }
        }
    }

    /// 只处理事件涉及到的路径，不再遍历整个目录。
    func diff(paths: [String], root: URL, completion: @escaping (FolderDiff) -> Void) {
        queue.async {
            let rootURL = Self.canonicalRoot(root)
            let rootPath = rootURL.path
            let rawRootPath = root.standardizedFileURL.path
            let keys = self.resourceKeys
            var result = FolderDiff()
            var gonePaths: [String] = []
            var addedDirectories: [(url: URL, stamp: DirectoryStamp)] = []
            var stamps = self.directoryStamps

            // FSEvents 通常已返回真实路径；若沿用监听时传入的写法（例如 /tmp），换成真实路径再比对。
            func canonicalPath(_ path: String) -> String {
                if path == rootPath || path.hasPrefix(rootPath + "/") { return path }
                if path.hasPrefix(rawRootPath + "/") {
                    return rootPath + path.dropFirst(rawRootPath.count)
                }
                return path
            }

            for path in Set(paths) {
                let url = URL(fileURLWithPath: canonicalPath(path))
                let urlPath = url.path
                guard urlPath == rootPath || urlPath.hasPrefix(rootPath + "/") else { continue }

                guard let values = try? url.resourceValues(forKeys: keys) else {
                    gonePaths.append(urlPath)
                    continue
                }

                if values.isDirectory == true {
                    // 递归扫描：补扫新目录或识别目录改名。
                    guard values.isSymbolicLink != true else { continue }
                    let stamp = DirectoryStamp(
                        fileID: values.fileResourceIdentifier as? Data,
                        modificationDate: values.contentModificationDate
                    )
                    // 目录事件不代表子项有变化：fileID 与 mtime 都没变时，
                    // 子项增删改名必然已经更新过 mtime，可跳过整棵子树。
                    if stamps[urlPath] == stamp { continue }
                    addedDirectories.append((url, stamp))
                    continue
                }

                if let item = self.makeItem(for: url, values: values, rootPath: rootPath) {
                    result.upserts.append(item)
                } else {
                    result.removals.insert(url)
                }
            }

            // 目录改名：旧目录和新目录的 fileID 相同，直接迁移前缀，不重新枚举子树。
            var remainingDirectories = addedDirectories
            if self.directoryRootPath == rootPath {
                var consumedGone = Set<String>()
                remainingDirectories = []

                for added in addedDirectories {
                    let match = gonePaths.first { path in
                        guard !consumedGone.contains(path),
                              let knownID = stamps[path]?.fileID
                        else { return false }
                        return knownID == added.stamp.fileID
                    }

                    guard let match, let fileID = added.stamp.fileID else {
                        remainingDirectories.append(added)
                        continue
                    }

                    consumedGone.insert(match)
                    result.moves.append(FolderMove(
                        fromPath: match,
                        toPath: added.url.path,
                        displayPrefix: self.relativePath(for: added.url, rootPath: rootPath)
                    ))

                    // 目录表按前缀迁移，后续再改名仍能识别。
                    let fromPrefix = match + "/"
                    let toPrefix = added.url.path + "/"
                    let descendants = stamps.keys.filter { $0.hasPrefix(fromPrefix) }
                    for path in descendants {
                        if let value = stamps[path] {
                            stamps[toPrefix + path.dropFirst(fromPrefix.count)] = value
                        }
                        stamps.removeValue(forKey: path)
                    }
                    stamps.removeValue(forKey: match)
                    stamps[added.url.path] = DirectoryStamp(
                        fileID: fileID,
                        modificationDate: added.stamp.modificationDate
                    )
                }

                gonePaths.removeAll { consumedGone.contains($0) }
            }

            for added in remainingDirectories {
                result.upserts.append(contentsOf: self.scanSubtree(
                    added.url,
                    rootPath: rootPath,
                    stamps: &stamps
                ))
            }

            for path in gonePaths {
                result.removals.insert(URL(fileURLWithPath: path))
                result.removedDirectoryPrefixes.append(path)

                let prefix = path + "/"
                for key in stamps.keys.filter({ $0 == path || $0.hasPrefix(prefix) }) {
                    stamps.removeValue(forKey: key)
                }
            }

            self.directoryStamps = stamps

            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    static func isOrderedBefore(_ lhs: ImageItem, _ rhs: ImageItem) -> Bool {
        ImageItem.isOrderedBefore(lhs, rhs)
    }

    /// 内容指纹：逐项哈希后异或，与列表顺序无关（扫描与增量合并的排序
    /// 在比较器相等时可能不同，不应因此判定内容变化）。
    static func fingerprint(of items: [ImageItem]) -> UInt64 {
        var accumulator: UInt64 = 0
        for item in items {
            accumulator ^= itemFingerprint(item)
        }
        return (accumulator ^ UInt64(items.count)) &* 0x1000_0000_01b3
    }

    private static func itemFingerprint(_ item: ImageItem) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in item.displayPath.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x1000_0000_01b3
        }
        let stamp = item.modificationDate?.timeIntervalSince1970.bitPattern ?? 0
        hash = (hash ^ stamp) &* 0x1000_0000_01b3
        hash = (hash ^ UInt64(bitPattern: item.fileSize)) &* 0x1000_0000_01b3
        if let fileID = item.fileID {
            for byte in fileID {
                hash = (hash ^ UInt64(byte)) &* 0x1000_0000_01b3
            }
        }
        return hash
    }

    /// 统一成真实路径，保证与 FSEvents 事件路径、目录枚举结果可比。
    /// 注意 `resolvingSymlinksInPath` 不会展开 `/tmp`、`/var` 这类系统链接，必须用 canonicalPathKey。
    static func canonicalRoot(_ url: URL) -> URL {
        let standardized = url.standardizedFileURL
        if let canonical = (try? standardized.resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath {
            return URL(fileURLWithPath: canonical, isDirectory: true)
        }
        return standardized
    }

    private func makeItem(
        for url: URL,
        values: URLResourceValues?,
        rootPath: String
    ) -> ImageItem? {
        guard let values else { return nil }
        guard values.isSymbolicLink != true, values.isRegularFile == true else { return nil }
        guard FormatRegistry.isSupported(url: url) else { return nil }

        let displayPath = relativePath(for: url, rootPath: rootPath)
        return ImageItem(
            url: url,
            displayPath: displayPath,
            modificationDate: values.contentModificationDate,
            fileID: values.fileResourceIdentifier as? Data,
            creationDate: values.creationDate,
            fileSize: Int64(values.fileSize ?? 0)
        )
    }

    private func relativePath(for url: URL, rootPath: String) -> String {
        let path = url.path
        if path.hasPrefix(rootPath + "/") {
            return String(path.dropFirst(rootPath.count + 1))
        }
        return url.lastPathComponent
    }

    private func scanSubtree(
        _ directory: URL,
        rootPath: String,
        stamps: inout [String: DirectoryStamp]
    ) -> [ImageItem] {
        let fileManager = FileManager.default
        var items: [ImageItem] = []

        if let values = try? directory.resourceValues(forKeys: resourceKeys) {
            stamps[directory.path] = DirectoryStamp(
                fileID: values.fileResourceIdentifier as? Data,
                modificationDate: values.contentModificationDate
            )
        }

        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return items
        }

        while let url = enumerator.nextObject() as? URL {
            guard let values = try? url.resourceValues(forKeys: resourceKeys) else { continue }

            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }

            if values.isDirectory == true {
                stamps[url.path] = DirectoryStamp(
                    fileID: values.fileResourceIdentifier as? Data,
                    modificationDate: values.contentModificationDate
                )
                continue
            }

            if let item = makeItem(for: url, values: values, rootPath: rootPath) {
                items.append(item)
            }
        }

        return items
    }
}
