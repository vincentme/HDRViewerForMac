import Foundation
import CoreImage
import CoreGraphics
import ImageIO

enum UltraHDRDecodeError: LocalizedError {
    case notUltraHDR
    case cannotOpen
    case cannotDecode

    var errorDescription: String? {
        switch self {
        case .notUltraHDR:
            return L10n.t("不是 Ultra HDR 图像", "Not an Ultra HDR image")
        case .cannotOpen:
            return L10n.t("无法打开 Ultra HDR 文件", "Could not open Ultra HDR file")
        case .cannotDecode:
            return L10n.t("Ultra HDR 解码失败", "Ultra HDR decoding failed")
        }
    }
}

/// libultrahdr C API 封装：把 gain map 与 base image 融合成线性 HDR。
final class UltraHDRImageDecoder {
    static func decode(url: URL) throws -> LoadedImage {
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw UltraHDRDecodeError.cannotOpen
        }

        let isUltraHDR = data.withUnsafeBytes { rawBuffer -> Bool in
            guard let base = rawBuffer.baseAddress else { return false }
            return is_uhdr_image(UnsafeMutableRawPointer(mutating: base), Int32(data.count)) != 0
        }
        guard isUltraHDR else {
            throw UltraHDRDecodeError.notUltraHDR
        }

        guard let decoder = uhdr_create_decoder() else {
            throw UltraHDRDecodeError.cannotDecode
        }
        defer { uhdr_release_decoder(decoder) }

        let mutableData = NSMutableData(data: data)
        var compressed = uhdr_compressed_image_t()
        compressed.data = mutableData.mutableBytes
        compressed.data_sz = mutableData.length
        compressed.capacity = mutableData.length
        compressed.cg = UHDR_CG_UNSPECIFIED
        compressed.ct = UHDR_CT_UNSPECIFIED
        compressed.range = UHDR_CR_FULL_RANGE

        try check(uhdr_dec_set_image(decoder, &compressed))
        try check(uhdr_dec_set_out_img_format(decoder, UHDR_IMG_FMT_64bppRGBAHalfFloat))
        try check(uhdr_dec_set_out_color_transfer(decoder, UHDR_CT_LINEAR))
        try check(uhdr_dec_set_out_max_display_boost(decoder, 16.0))
        try check(uhdr_dec_probe(decoder))

        var headroom: Float = 4.0
        if let metadata = uhdr_dec_get_gainmap_metadata(decoder) {
            let boost = max(
                metadata.pointee.max_content_boost.0,
                max(metadata.pointee.max_content_boost.1, metadata.pointee.max_content_boost.2)
            )
            headroom = max(1.0, min(boost, 16.0))
        }

        try check(uhdr_decode(decoder))

        guard let decoded = uhdr_get_decoded_image(decoder) else {
            throw UltraHDRDecodeError.cannotDecode
        }
        guard decoded.pointee.fmt == UHDR_IMG_FMT_64bppRGBAHalfFloat,
              let planes = decoded.pointee.planes.0
        else {
            throw UltraHDRDecodeError.cannotDecode
        }

        let width = Int(decoded.pointee.w)
        let height = Int(decoded.pointee.h)
        let stride = Int(decoded.pointee.stride.0)
        guard width > 0, height > 0, stride > 0 else {
            throw UltraHDRDecodeError.cannotDecode
        }

        let bytesPerRow = stride * 8
        let pixelData = Data(bytes: planes, count: bytesPerRow * height)
        let colorSpace = colorSpace(for: decoded.pointee.cg)
        let image = CIImage(
            bitmapData: pixelData,
            bytesPerRow: bytesPerRow,
            size: CGSize(width: width, height: height),
            format: .RGBAh,
            colorSpace: colorSpace
        )

        let orientation = sourceOrientation(for: url)
        let metadata = ImageMetadataBuilder.make(
            width: width,
            height: height,
            // libultrahdr 输出 64bpp RGBA half float；源是 8-bit JPEG + 增益图。
            bitDepth: 16,
            hasAlpha: false,
            colorSpaceName: colorSpace.name as String? ?? "Linear",
            contentHeadroom: headroom,
            orientation: orientation,
            sourceBitDepth: sourceBitDepth(url: url)
        )

        NSLog("[HDRViewer] ultrahdr \(url.lastPathComponent) \(width)x\(height) headroom=\(headroom) gamut=\(decoded.pointee.cg.rawValue)")
        return LoadedImage(image: image, metadata: metadata)
    }

    private static func check(_ info: uhdr_error_info_t) throws {
        guard info.error_code == UHDR_CODEC_OK else {
            NSLog("[HDRViewer] ultrahdr error \(info.error_code.rawValue)")
            throw UltraHDRDecodeError.cannotDecode
        }
    }

    private static func colorSpace(for gamut: uhdr_color_gamut_t) -> CGColorSpace {
        switch gamut {
        case UHDR_CG_BT_709:
            return CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        case UHDR_CG_DISPLAY_P3:
            return CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
        case UHDR_CG_BT_2100:
            return CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
        default:
            return CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
        }
    }

    private static func sourceOrientation(for url: URL) -> CGImagePropertyOrientation {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let raw = (properties[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value
        else {
            return .up
        }
        return CGImagePropertyOrientation(rawValue: raw) ?? .up
    }

    /// 源 JPEG 的位深；读不到时返回 nil，界面只显示解码位深。
    private static func sourceBitDepth(url: URL) -> Int? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let depth = properties[kCGImagePropertyDepth] as? NSNumber
        else {
            return nil
        }
        return depth.intValue
    }
}
