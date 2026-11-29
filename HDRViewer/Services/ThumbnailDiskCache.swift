import AppKit
import ImageIO
import UniformTypeIdentifiers
import CryptoKit

/// 缩略图磁盘缓存：按「文件 ID + mtime + 尺寸」取 key，跨启动复用。
final class ThumbnailDiskCache {
    /// 文件名前缀带版本号：换 key 方案时旧文件不会命中，启动时统一清掉。
    private static let fileNamePrefix = "v2-"
    private static let fileExtension = "thumb"

    private let ioQueue = DispatchQueue(label: "com.yunlu.HDRViewer.thumbnail.disk", qos: .utility)
    private let directory: URL
    private let totalLimit: Int64 = 512 * 1024 * 1024
    private let trimTarget: Int64 = 256 * 1024 * 1024
    private let maxAge: TimeInterval = 60 * 24 * 60 * 60
    private var writeCount = 0

    init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        directory = base
            .appendingPathComponent("com.yunlu.HDRViewer", isDirectory: true)
            .appendingPathComponent("Thumbnails", isDirectory: true)

        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSLog("[HDRViewer] thumbnail cache \(directory.path)")

        ioQueue.async { [weak self] in
            self?.removeLegacyEntries()
            self?.trimIfNeeded()
        }
    }

    /// key 优先用文件系统标识，文件改名/移动后仍能命中；拿不到标识时退回路径。
    func key(fileID: Data?, path: String, modified: Date?, pixelSize: CGFloat, scale: CGFloat) -> String {
        let identity = fileID.map { data in
            "id:" + data.map { String(format: "%02x", $0) }.joined()
        } ?? "path:" + path
        let raw = "\(identity)|\(modified?.timeIntervalSince1970 ?? 0)|\(Int(pixelSize.rounded()))|\(Int(scale.rounded()))"
        return SHA256.hash(data: Data(raw.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// 同步读盘，调用方需自行保证在后台队列执行。
    func load(_ key: String) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(fileURL(for: key) as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    }

    func store(_ image: CGImage, key: String) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            let url = self.fileURL(for: key)
            let hasAlpha = Self.hasAlpha(image)
            let type = hasAlpha ? UTType.png.identifier : UTType.jpeg.identifier

            guard let destination = CGImageDestinationCreateWithURL(
                url as CFURL,
                type as CFString,
                1,
                nil
            ) else {
                return
            }

            let options: [CFString: Any] = hasAlpha
                ? [:]
                : [kCGImageDestinationLossyCompressionQuality: 0.85]
            CGImageDestinationAddImage(destination, image, options as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return }

            self.writeCount += 1
            if self.writeCount % 64 == 0 {
                self.trimIfNeeded()
            }
        }
    }

    /// 统计当前磁盘占用。
    func size(completion: @escaping (Int64) -> Void) {
        ioQueue.async {
            let total = Self.directorySize(self.directory)
            DispatchQueue.main.async {
                completion(total)
            }
        }
    }

    /// 清空缓存目录，回调返回释放的字节数。
    func removeAll(completion: ((Int64) -> Void)? = nil) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            let fileManager = FileManager.default
            var released: Int64 = 0

            if let enumerator = fileManager.enumerator(
                at: self.directory,
                includingPropertiesForKeys: [.fileSizeKey],
                options: [.skipsHiddenFiles]
            ) {
                for case let url as URL in enumerator {
                    let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
                    if (try? fileManager.removeItem(at: url)) != nil {
                        released += size
                    }
                }
            }

            self.writeCount = 0
            NSLog("[HDRViewer] thumbnail cache cleared \(released / 1024 / 1024) MB")
            DispatchQueue.main.async {
                completion?(released)
            }
        }
    }

    private func fileURL(for key: String) -> URL {
        directory
            .appendingPathComponent(Self.fileNamePrefix + key)
            .appendingPathExtension(Self.fileExtension)
    }

    /// 删除旧 key 方案（无版本前缀）留下的文件。
    private func removeLegacyEntries() {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        var count = 0
        var released: Int64 = 0

        for case let url as URL in enumerator {
            guard url.pathExtension == Self.fileExtension,
                  !url.lastPathComponent.hasPrefix(Self.fileNamePrefix)
            else { continue }

            let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            if (try? fileManager.removeItem(at: url)) != nil {
                count += 1
                released += size
            }
        }

        if count > 0 {
            NSLog("[HDRViewer] thumbnail cache removed \(count) legacy entries (\(released / 1024 / 1024) MB)")
        }
    }

    private func trimIfNeeded() {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        var entries: [(url: URL, size: Int64, date: Date)] = []
        var total: Int64 = 0
        let now = Date()

        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = values.fileSize
            else { continue }

            let date = values.contentModificationDate ?? .distantPast
            if now.timeIntervalSince(date) > maxAge {
                try? fileManager.removeItem(at: url)
                continue
            }

            entries.append((url, Int64(size), date))
            total += Int64(size)
        }

        guard total > totalLimit else { return }

        for entry in entries.sorted(by: { $0.date < $1.date }) {
            guard total > trimTarget else { break }
            try? fileManager.removeItem(at: entry.url)
            total -= entry.size
        }

        NSLog("[HDRViewer] thumbnail cache trimmed to \(total / 1024 / 1024) MB")
    }

    private static func directorySize(_ directory: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var total: Int64 = 0
        for case let url as URL in enumerator {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }

    private static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        default:
            return true
        }
    }
}
