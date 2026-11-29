import AppKit
import ImageIO
import UniformTypeIdentifiers
import CryptoKit

/// 缩略图磁盘缓存：按「路径 + mtime + 尺寸」取 key，跨启动复用。
final class ThumbnailDiskCache {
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
        let url = directory.appendingPathComponent(key).appendingPathExtension("thumb")
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    }

    func store(_ image: CGImage, key: String) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            let url = self.directory.appendingPathComponent(key).appendingPathExtension("thumb")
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

    private static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        default:
            return true
        }
    }
}
