import Foundation
import CoreImage
import CoreGraphics

/// float 容器（EXR、Radiance、32-bit float TIFF、后续的 PFM）在 ImageIO 里
/// `contentHeadroom` 恒为 0：这类文件没有 gain map，也没有 CICP/`mdcv` 元数据，
/// 动态范围只体现在像素值本身。这里用一次 1×1 的降采样统计峰值亮度来补齐。
enum HeadroomEstimator {
    /// 估算上限：避免异常数据把 headroom 推到无意义的量级。
    static let maximumHeadroom: Float = 64

    private static let colorSpace: CGColorSpace = {
        CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
    }()

    private static let context = CIContext(options: [
        .workingColorSpace: colorSpace,
        .outputColorSpace: colorSpace,
        .cacheIntermediates: false
    ])

    /// 返回至少 1.0 的内容 headroom。每次解码只算一次，不做缓存：
    /// 同一路径的内容可能被改写，按路径缓存会拿到过期的 headroom。
    static func peakHeadroom(of image: CIImage) -> Float {
        let extent = image.extent
        guard extent.width >= 1, extent.height >= 1,
              extent.width.isFinite, extent.height.isFinite
        else { return 1 }

        guard let filter = CIFilter(name: "CIAreaMaximum") else { return 1 }
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(CIVector(cgRect: extent), forKey: kCIInputExtentKey)
        guard let output = filter.outputImage else { return 1 }

        // 区域统计的输出是 1×1，但原点跟随输入，按 output.extent 渲染最稳妥。
        let bounds = output.extent
        guard bounds.width >= 1, bounds.height >= 1 else { return 1 }

        var pixel = [Float](repeating: 0, count: 4)
        context.render(
            output,
            toBitmap: &pixel,
            rowBytes: 4 * MemoryLayout<Float>.size,
            bounds: bounds,
            format: .RGBAf,
            colorSpace: colorSpace
        )

        // 峰值按最大通道取值：比亮度加权更保守，不会漏掉饱和高光。
        let peak = max(pixel[0], max(pixel[1], pixel[2]))
        guard peak.isFinite, peak > 1 else { return 1 }
        return min(peak, maximumHeadroom)
    }
}
