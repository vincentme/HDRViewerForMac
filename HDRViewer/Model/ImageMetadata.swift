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
    var colorSpaceName: String
    var contentHeadroom: Float
    var orientation: CGImagePropertyOrientation
    var gainMap: GainMapSummary? = nil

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
