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

/// 一批 FSEvents 事件对应的列表变更。
struct FolderDiff {
    /// 新增或内容已变化的文件；同 URL 会覆盖旧项。
    var upserts: [ImageItem] = []
    /// 已删除或不再受支持的文件。
    var removals: Set<URL> = []
    /// 已消失的目录路径，用于按前缀清理其下所有项。
    var removedDirectoryPrefixes: [String] = []
}

final class FolderScanner {
    private let queue = DispatchQueue(label: "com.yunlu.HDRViewer.scan", qos: .userInitiated)
    private let resourceKeys: Set<URLResourceKey> = [
        .isRegularFileKey,
        .isDirectoryKey,
        .isSymbolicLinkKey,
        .contentModificationDateKey
    ]

    func scan(root: URL, scope: FolderScope, completion: @escaping (ScanResult) -> Void) -> ScanTask {
        let task = ScanTask()

        queue.async {
            let rootURL = Self.canonicalRoot(root)
            let rootPath = rootURL.path
            let keys = self.resourceKeys
            var items: [ImageItem] = []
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

                    if values.isDirectory == true { continue }
                    if let item = self.makeItem(for: url, values: values, rootPath: rootPath, scope: scope) {
                        items.append(item)
                    }
                }
            }

            items.sort(by: Self.isOrderedBefore)

            guard !task.isCancelled else { return }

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
            var directoriesToScan: [URL] = []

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
                    // 路径已消失：移除对应项；若是目录，按前缀清理其子项。
                    result.removals.insert(url)
                    result.removedDirectoryPrefixes.append(urlPath)
                    continue
                }

                if values.isDirectory == true {
                    // 当前文件夹模式不列出子目录内容；递归模式补扫该子树。
                    guard scope == .recursive, values.isSymbolicLink != true else { continue }
                    directoriesToScan.append(url)
                    continue
                }

                if let item = self.makeItem(for: url, values: values, rootPath: rootPath, scope: scope) {
                    result.upserts.append(item)
                } else {
                    result.removals.insert(url)
                }
            }

            for directory in directoriesToScan {
                result.upserts.append(contentsOf: self.scanSubtree(directory, rootPath: rootPath, scope: scope))
            }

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
            modificationDate: values.contentModificationDate
        )
    }

    private func relativePath(for url: URL, rootPath: String) -> String {
        let path = url.path
        if path.hasPrefix(rootPath + "/") {
            return String(path.dropFirst(rootPath.count + 1))
        }
        return url.lastPathComponent
    }

    private func scanSubtree(_ directory: URL, rootPath: String, scope: FolderScope) -> [ImageItem] {
        let fileManager = FileManager.default
        var items: [ImageItem] = []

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
            if values.isDirectory == true { continue }

            if let item = makeItem(for: url, values: values, rootPath: rootPath, scope: scope) {
                items.append(item)
            }
        }

        return items
    }
}
