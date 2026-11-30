import Foundation
import CoreImage
import ImageIO

enum RawDecodeError: LocalizedError {
    case cannotOpen
    case cannotDecode

    var errorDescription: String? {
        switch self {
        case .cannotOpen:
            return L10n.t("无法打开 RAW 文件", "Could not open RAW file")
        case .cannotDecode:
            return L10n.t("RAW 解码失败", "RAW decoding failed")
        }
    }
}

final class RawImageDecoder {
    static let supportedExtensions: Set<String> = [
        "dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2",
        "pef", "srw", "3fr", "erf", "kdc", "mef", "mos", "nrw",
        "sr2", "srf", "x3f"
    ]

    static func decode(url: URL) throws -> LoadedImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw RawDecodeError.cannotOpen
        }

        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientationRaw = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        let orientation = CGImagePropertyOrientation(rawValue: orientationRaw) ?? .up

        guard let filter = CIRAWFilter(imageURL: url) else {
            throw RawDecodeError.cannotDecode
        }

        filter.isDraftModeEnabled = false
        filter.extendedDynamicRangeAmount = 1.0
        filter.scaleFactor = 1.0
        // 让 CIRAWFilter 输出未旋转像素，旋转统一交给渲染器，避免二次旋转。
        filter.orientation = .up

        guard let image = filter.outputImage else {
            throw RawDecodeError.cannotDecode
        }

        let nativeSize = filter.nativeSize
        let width = Int(nativeSize.width.rounded())
        let height = Int(nativeSize.height.rounded())
        let metadata = ImageMetadata(
            width: width > 0 ? width : Int(image.extent.width),
            height: height > 0 ? height : Int(image.extent.height),
            bitDepth: 16,
            hasAlpha: false,
            frameCount: 1,
            colorSpaceName: "RAW (CIRAWFilter)",
            // RAW 高光余量因相机/场景而异；4x 足够覆盖常见 HDR RAW，SDR 内容不会被压缩。
            contentHeadroom: 4.0,
            orientation: orientation
        )

        NSLog("[HDRViewer] raw \(url.lastPathComponent) \(metadata.width)x\(metadata.height) orientation=\(orientationRaw)")
        return LoadedImage(image: image, metadata: metadata)
    }
}
