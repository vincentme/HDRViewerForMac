import Foundation
import ImageIO

/// 各格式解码器共用的元数据构造：统一处理单帧默认值、尺寸和 headroom 归一化。
enum ImageMetadataBuilder {
    static func make(
        width: Int,
        height: Int,
        bitDepth: Int,
        hasAlpha: Bool,
        frameCount: Int = 1,
        frameDelays: [Double] = [],
        loopCount: Int = 0,
        proxyFactor: Int = 1,
        colorSpaceName: String,
        contentHeadroom: Float,
        orientation: CGImagePropertyOrientation,
        gainMap: GainMapSummary? = nil,
        exif: ExifSummary? = nil,
        sourceBitDepth: Int? = nil,
        isRAW: Bool = false
    ) -> ImageMetadata {
        let frames = max(frameCount, 1)
        let headroom = contentHeadroom.isFinite ? max(contentHeadroom, 1) : 1
        return ImageMetadata(
            width: max(width, 1),
            height: max(height, 1),
            bitDepth: max(bitDepth, 1),
            hasAlpha: hasAlpha,
            frameCount: frames,
            frameDelays: frames > 1 ? frameDelays : [],
            loopCount: frames > 1 ? loopCount : 0,
            proxyFactor: max(proxyFactor, 1),
            colorSpaceName: colorSpaceName,
            contentHeadroom: headroom,
            orientation: orientation,
            gainMap: gainMap,
            exif: exif,
            sourceBitDepth: sourceBitDepth.flatMap { $0 > 0 ? $0 : nil },
            isRAW: isRAW
        )
    }
}
