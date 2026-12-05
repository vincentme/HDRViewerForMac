import Foundation
import ImageIO

/// 供 headroom 调试面板展示的增益图信息。
struct GainMapSummary: Equatable {
    var source: String
    var metadata: GainMapMetadata
}

struct ImageMetadata {
    var width: Int
    var height: Int
    var bitDepth: Int
    var hasAlpha: Bool
    var frameCount: Int
    /// 每帧显示时长（秒）。多页 TIFF 这类没有动画时长的容器为空。
    var frameDelays: [Double] = []
    /// 0 表示无限循环。
    var loopCount: Int = 0
    /// 大图代理解码的缩小倍数（1 表示全尺寸）。
    var proxyFactor: Int = 1
    var colorSpaceName: String
    var contentHeadroom: Float
    var orientation: CGImagePropertyOrientation
    var gainMap: GainMapSummary? = nil
    /// EXIF 拍摄参数；没有 EXIF 的格式为 nil。
    var exif: ExifSummary? = nil
    /// 文件源位深；解码精度与之不同（如 8-bit 源融合为 16-bit 浮点）时用于同时标注。
    var sourceBitDepth: Int? = nil
    /// 是否由 `CIRAWFilter` 解出的 RAW。
    /// RAW 是场景线性数据，即使 EDR=0 让峰值回落到 1.0 也不能当作 SDR 图处理。
    var isRAW: Bool = false

    /// HUD / 信息面板使用：色域 · 传递函数。
    var colorSpaceDisplayName: String {
        ColorSpaceDescription.displayName(for: colorSpaceName)
    }

    /// 源位深与解码位深不同时同时标注，例如「10-bit 源 / 16-bit 解码」。
    var bitDepthDescription: String {
        guard let sourceBitDepth, sourceBitDepth > 0, sourceBitDepth != bitDepth else {
            return "\(bitDepth)-bit"
        }
        return L10n.t(
            "\(sourceBitDepth)-bit 源 / \(bitDepth)-bit 解码",
            "\(sourceBitDepth)-bit source / \(bitDepth)-bit decoded"
        )
    }

    var proxyNote: String? {
        guard proxyFactor > 1 else { return nil }
        let width = width / proxyFactor
        let height = height / proxyFactor
        return L10n.isChinese
            ? "\(width) × \(height)（代理 1/\(proxyFactor)）"
            : "\(width) × \(height) (proxy 1/\(proxyFactor))"
    }

    /// 多帧内容的时序信息；单帧返回 nil。
    var animation: FrameAnimation? {
        guard frameCount > 1 else { return nil }
        return FrameAnimation(count: frameCount, delays: frameDelays, loopCount: loopCount)
    }

    var orientationName: String {
        switch orientation {
        case .up:
            return "↑"
        case .upMirrored:
            return "↑ mirrored"
        case .down:
            return "↓"
        case .downMirrored:
            return "↓ mirrored"
        case .leftMirrored:
            return "← mirrored"
        case .right:
            return "→"
        case .rightMirrored:
            return "→ mirrored"
        case .left:
            return "←"
        @unknown default:
            return "orientation \(orientation.rawValue)"
        }
    }
}

/// 把 CGColorSpace 的原始名称整理成「色域 · 传递函数」；无法识别的名称原样返回。
enum ColorSpaceDescription {
    static func displayName(for rawName: String) -> String {
        let lower = rawName.lowercased()
        // 「Linear」「Unknown」这类回退值没有色域信息，保持原样。
        if lower.isEmpty || lower == "linear" || lower == "unknown" {
            return rawName
        }
        let gamut: String?
        if lower.contains("2100") || lower.contains("2020") {
            gamut = "BT.2020"
        } else if lower.contains("dcip3") || lower.contains("dci-p3") {
            gamut = "DCI-P3"
        } else if lower.contains("displayp3") || lower.contains("display p3") {
            gamut = "Display P3"
        } else if lower.contains("adobe") {
            gamut = "Adobe RGB"
        } else if lower.contains("romm") || lower.contains("prophoto") {
            gamut = "ProPhoto"
        } else if lower.contains("acescg") || lower.contains("acescc") {
            gamut = "ACEScg"
        } else if lower.contains("709") {
            gamut = "BT.709"
        } else if lower.contains("srgb") || lower.contains("genericrgb") {
            gamut = "sRGB"
        } else {
            gamut = nil
        }
        guard let gamut else { return rawName }
        if lower.contains("linear") { return "\(gamut) · Linear" }
        if lower.contains("hlg") { return "\(gamut) · HLG" }
        if lower.contains("pq") { return "\(gamut) · PQ" }
        if lower.contains("srgbgamma") { return "\(gamut) · sRGB" }
        switch gamut {
        case "sRGB":
            return "sRGB"
        case "Display P3", "BT.709":
            return "\(gamut) · sRGB"
        case "DCI-P3":
            return "DCI-P3 · Gamma 2.6"
        case "Adobe RGB":
            return "Adobe RGB · Gamma 2.2"
        case "ProPhoto":
            return "ProPhoto · Gamma 1.8"
        default:
            // BT.2020 SDR、ACEScg 等传递函数不明确时只显示色域。
            return gamut
        }
    }
}
