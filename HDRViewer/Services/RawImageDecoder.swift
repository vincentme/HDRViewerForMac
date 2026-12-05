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

    /// `extendedDynamicRangeAmount` 的系统默认值：既保留高光余量，又不做额外提亮。
    static let defaultExtendedDynamicRangeAmount: Float = 1.0

    /// - Parameter extendedDynamicRangeAmount: `CIRAWFilter` 的 EDR 强度（0…2）。
    ///   0 关闭 EDR，1 为默认输出，2 为最大高光余量。
    static func decode(
        url: URL,
        extendedDynamicRangeAmount: Float = defaultExtendedDynamicRangeAmount
    ) throws -> LoadedImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw RawDecodeError.cannotOpen
        }

        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientationRaw = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        let orientation = CGImagePropertyOrientation(rawValue: orientationRaw) ?? .up

        guard let filter = CIRAWFilter(imageURL: url) else {
            throw RawDecodeError.cannotDecode
        }

        let edr = extendedDynamicRangeAmount.isFinite
            ? min(max(extendedDynamicRangeAmount, 0), 2)
            : defaultExtendedDynamicRangeAmount
        filter.isDraftModeEnabled = false
        filter.extendedDynamicRangeAmount = edr
        filter.scaleFactor = 1.0
        // 让 CIRAWFilter 输出未旋转像素，旋转统一交给渲染器，避免二次旋转。
        filter.orientation = .up

        guard let image = filter.outputImage else {
            throw RawDecodeError.cannotDecode
        }

        let nativeSize = filter.nativeSize
        let width = Int(nativeSize.width.rounded())
        let height = Int(nativeSize.height.rounded())
        // CIRAWFilter 没有写 headroom 元数据，EDR 输出只体现在像素峰值上：
        // 用一次全图统计实测，让 HUD / 直方图反映当前 EDR 设置下的真实峰值。
        let headroom = HeadroomEstimator.peakHeadroom(of: image)
        let metadata = ImageMetadataBuilder.make(
            width: width > 0 ? width : Int(image.extent.width),
            height: height > 0 ? height : Int(image.extent.height),
            bitDepth: 16,
            hasAlpha: false,
            colorSpaceName: "RAW (CIRAWFilter)",
            contentHeadroom: headroom,
            orientation: orientation,
            isRAW: true
        )

        NSLog("[HDRViewer] raw \(url.lastPathComponent) \(metadata.width)x\(metadata.height) orientation=\(orientationRaw) edr=\(String(format: "%.1f", edr)) headroom=\(String(format: "%.2f", headroom))")
        return LoadedImage(image: image, metadata: metadata)
    }
}
