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
