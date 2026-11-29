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

struct ScanResult {
    let items: [ImageItem]
    let skippedCount: Int
}

/// 一次目录改名：把列表里 `fromPath` 前缀的项迁移到 `toPath`。
struct FolderMove {
    let fromPath: String
    let toPath: String
    /// 新目录在列表中的相对前缀（递归模式）；当前文件夹模式为空串。
    let displayPrefix: String
}

/// 一批 FSEvents 事件对应的列表变更。
struct FolderDiff {
    /// 新增或内容已变化的文件；同 URL 会覆盖旧项。
    var upserts: [ImageItem] = []
    /// 已删除或不再受支持的文件。
    var removals: Set<URL> = []
    /// 已消失的目录路径，用于按前缀清理其下所有项。
    var removedDirectoryPrefixes: [String] = []
    /// 目录改名，按前缀迁移已有项，不重新枚举。
    var moves: [FolderMove] = []
}

final class FolderScanner {
    private let queue = DispatchQueue(label: "com.yunlu.HDRViewer.scan", qos: .userInitiated)
    private let resourceKeys: Set<URLResourceKey> = [
        .isRegularFileKey,
        .isDirectoryKey,
        .isSymbolicLinkKey,
        .contentModificationDateKey,
        .fileResourceIdentifierKey
    ]

    /// 当前列表里各目录的文件系统标识，用来识别目录改名；只在 queue 上访问。
    private var directoryIDs: [String: Data] = [:]
    private var directoryRootPath: String?

    func scan(root: URL, scope: FolderScope, completion: @escaping (ScanResult) -> Void) -> ScanTask {
        let task = ScanTask()

        queue.async {
            let rootURL = Self.canonicalRoot(root)
            let rootPath = rootURL.path
            let keys = self.resourceKeys
            var items: [ImageItem] = []
            var directories: [String: Data] = [:]
            var skipped = 0

            let fileManager = FileManager.default

            switch scope {
            case .currentFolder:
                let urls = (try? fileManager.contentsOfDirectory(
                    at: rootURL,
                    includingPropertiesForKeys: Array(keys),
                    options: [.skipsHiddenFiles]
                )) ?? []

                for url in urls {
                    if task.isCancelled { break }
                    let values = try? url.resourceValues(forKeys: keys)
                    if let item = self.makeItem(for: url, values: values, rootPath: rootPath, scope: scope) {
                        items.append(item)
                    }
                }

            case .recursive:
                if let rootID = (try? rootURL.resourceValues(forKeys: [.fileResourceIdentifierKey]))?
                    .fileResourceIdentifier as? Data {
                    directories[rootPath] = rootID
                }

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
                        if let fileID = values.fileResourceIdentifier as? Data {
                            directories[url.path] = fileID
                        }
                        continue
                    }

                    if let item = self.makeItem(for: url, values: values, rootPath: rootPath, scope: scope) {
                        items.append(item)
                    }
                }
            }

            items.sort(by: Self.isOrderedBefore)

            guard !task.isCancelled else { return }

            self.directoryIDs = directories
            self.directoryRootPath = rootPath

            DispatchQueue.main.async {
                completion(ScanResult(items: items, skippedCount: skipped))
            }
        }

        return task
    }

    /// 只处理事件涉及到的路径，不再遍历整个目录。
    func diff(paths: [String], root: URL, scope: FolderScope, completion: @escaping (FolderDiff) -> Void) {
        queue.async {
            let rootURL = Self.canonicalRoot(root)
            let rootPath = rootURL.path
            let rawRootPath = root.standardizedFileURL.path
            let keys = self.resourceKeys
            var result = FolderDiff()
            var gonePaths: [String] = []
            var addedDirectories: [(url: URL, fileID: Data?)] = []
            var directoryIDs = self.directoryIDs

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
                    // 当前文件夹模式不列出子目录内容；递归模式补扫或识别改名。
                    guard scope == .recursive, values.isSymbolicLink != true else { continue }
                    addedDirectories.append((url, values.fileResourceIdentifier as? Data))
                    continue
                }

                if let item = self.makeItem(for: url, values: values, rootPath: rootPath, scope: scope) {
                    result.upserts.append(item)
                } else {
                    result.removals.insert(url)
                }
            }

            // 目录改名：旧目录和新目录的 fileID 相同，直接迁移前缀，不重新枚举子树。
            var remainingDirectories = addedDirectories
            if scope == .recursive, self.directoryRootPath == rootPath {
                var consumedGone = Set<String>()
                remainingDirectories = []

                for added in addedDirectories {
                    let match = gonePaths.first { path in
                        guard !consumedGone.contains(path), let knownID = directoryIDs[path] else { return false }
                        return knownID == added.fileID
                    }

                    guard let match, let fileID = added.fileID else {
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
                    let descendants = directoryIDs.keys.filter { $0.hasPrefix(fromPrefix) }
                    for path in descendants {
                        if let value = directoryIDs[path] {
                            directoryIDs[toPrefix + path.dropFirst(fromPrefix.count)] = value
                        }
                        directoryIDs.removeValue(forKey: path)
                    }
                    directoryIDs.removeValue(forKey: match)
                    directoryIDs[added.url.path] = fileID
                }

                gonePaths.removeAll { consumedGone.contains($0) }
            }

            for added in remainingDirectories {
                result.upserts.append(contentsOf: self.scanSubtree(
                    added.url,
                    rootPath: rootPath,
                    scope: scope,
                    directoryIDs: &directoryIDs
                ))
            }

            for path in gonePaths {
                result.removals.insert(URL(fileURLWithPath: path))
                result.removedDirectoryPrefixes.append(path)

                let prefix = path + "/"
                for key in directoryIDs.keys.filter({ $0 == path || $0.hasPrefix(prefix) }) {
                    directoryIDs.removeValue(forKey: key)
                }
            }

            self.directoryIDs = directoryIDs

            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    static func isOrderedBefore(_ lhs: ImageItem, _ rhs: ImageItem) -> Bool {
        lhs.displayPath.localizedStandardCompare(rhs.displayPath) == .orderedAscending
    }

    /// 统一成真实路径，保证与 FSEvents 事件路径、目录枚举结果可比。
    /// 注意 `resolvingSymlinksInPath` 不会展开 `/tmp`、`/var` 这类系统链接，必须用 canonicalPathKey。
    private static func canonicalRoot(_ url: URL) -> URL {
        let standardized = url.standardizedFileURL
        if let canonical = (try? standardized.resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath {
            return URL(fileURLWithPath: canonical, isDirectory: true)
        }
        return standardized
    }

    private func makeItem(
        for url: URL,
        values: URLResourceValues?,
        rootPath: String,
        scope: FolderScope
    ) -> ImageItem? {
        guard let values else { return nil }
        guard values.isSymbolicLink != true, values.isRegularFile == true else { return nil }
        guard FormatRegistry.isSupported(url: url) else { return nil }

        let displayPath = scope == .recursive ? relativePath(for: url, rootPath: rootPath) : url.lastPathComponent
        return ImageItem(
            url: url,
            displayPath: displayPath,
            modificationDate: values.contentModificationDate,
            fileID: values.fileResourceIdentifier as? Data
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
        scope: FolderScope,
        directoryIDs: inout [String: Data]
    ) -> [ImageItem] {
        let fileManager = FileManager.default
        var items: [ImageItem] = []

        if let fileID = (try? directory.resourceValues(forKeys: [.fileResourceIdentifierKey]))?
            .fileResourceIdentifier as? Data {
            directoryIDs[directory.path] = fileID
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
                if let fileID = values.fileResourceIdentifier as? Data {
                    directoryIDs[url.path] = fileID
                }
                continue
            }

            if let item = makeItem(for: url, values: values, rootPath: rootPath, scope: scope) {
                items.append(item)
            }
        }

        return items
    }
}
