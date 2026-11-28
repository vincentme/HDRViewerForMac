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

final class FolderScanner {
    private let queue = DispatchQueue(label: "com.yunlu.HDRViewer.scan", qos: .userInitiated)

    func scan(root: URL, scope: FolderScope, completion: @escaping (ScanResult) -> Void) -> ScanTask {
        let task = ScanTask()

        queue.async {
            var items: [ImageItem] = []
            var skipped = 0

            let fileManager = FileManager.default
            let keys: Set<URLResourceKey> = [
                .isRegularFileKey,
                .isDirectoryKey,
                .isSymbolicLinkKey,
                .contentModificationDateKey
            ]
            let rootURL = root.standardizedFileURL
            let rootPath = rootURL.path

            func relativePath(for url: URL) -> String {
                let path = url.standardizedFileURL.path
                if path.hasPrefix(rootPath + "/") {
                    return String(path.dropFirst(rootPath.count + 1))
                }
                return url.lastPathComponent
            }

            func appendIfImage(_ url: URL, values: URLResourceValues?) {
                guard values?.isSymbolicLink != true else { return }
                guard values?.isRegularFile == true else { return }
                guard FormatRegistry.isSupported(url: url) else { return }

                let displayPath = scope == .recursive ? relativePath(for: url) : url.lastPathComponent
                items.append(ImageItem(
                    url: url,
                    displayPath: displayPath,
                    modificationDate: values?.contentModificationDate
                ))
            }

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
                    appendIfImage(url, values: values)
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
                    appendIfImage(url, values: values)
                }
            }

            items.sort {
                $0.displayPath.localizedStandardCompare($1.displayPath) == .orderedAscending
            }

            guard !task.isCancelled else { return }

            DispatchQueue.main.async {
                completion(ScanResult(items: items, skippedCount: skipped))
            }
        }

        return task
    }
}
