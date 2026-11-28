import Foundation
import ImageIO
import UniformTypeIdentifiers

enum FormatRegistry {
    /// 由 ImageIO 当前支持的 UTI 反推扩展名，避免维护一份容易过期的白名单。
    static let imageExtensions: Set<String> = {
        let identifiers = CGImageSourceCopyTypeIdentifiers() as? [String] ?? []
        var extensions = Set<String>()

        for identifier in identifiers {
            guard let type = UTType(identifier) else { continue }
            for ext in type.tags[.filenameExtension] ?? [] {
                extensions.insert(ext.lowercased())
            }
        }

        // ImageIO 能识别 UTI、但不适合作为 HDR Viewer 主路径的格式。
        extensions.remove("svg")
        extensions.remove("pdf")

        if extensions.isEmpty {
            extensions = [
                "jpg", "jpeg", "png", "heic", "heif", "avif", "webp",
                "tif", "tiff", "gif", "bmp", "jp2", "psd"
            ]
        }

        return extensions
    }()

    static func isSupported(url: URL) -> Bool {
        imageExtensions.contains(url.pathExtension.lowercased())
    }
}
