import Foundation

/// 基础观感调整；保存和实时显示共用同一套参数与数学。
///
/// 顺序与 Lightroom 基本面板一致：曝光、对比度、高光、阴影、白点、黑点。
struct ImageAdjustments: Equatable, Codable {
    /// 曝光，单位 EV。
    var exposure: Float
    var contrast: Float
    var highlights: Float
    var shadows: Float
    var whites: Float
    var blacks: Float

    init(
        exposure: Float = 0,
        contrast: Float = 0,
        highlights: Float = 0,
        shadows: Float = 0,
        whites: Float = 0,
        blacks: Float = 0
    ) {
        self.exposure = exposure
        self.contrast = contrast
        self.highlights = highlights
        self.shadows = shadows
        self.whites = whites
        self.blacks = blacks
    }

    static let identity = ImageAdjustments()

    var isIdentity: Bool {
        exposure == 0 && contrast == 0 && highlights == 0
            && shadows == 0 && whites == 0 && blacks == 0
    }

    func clamped() -> ImageAdjustments {
        ImageAdjustments(
            exposure: min(max(exposure, -3), 3),
            contrast: min(max(contrast, -1), 1),
            highlights: min(max(highlights, -1), 1),
            shadows: min(max(shadows, -1), 1),
            whites: min(max(whites, -1), 1),
            blacks: min(max(blacks, -1), 1)
        )
    }

    /// 估算调整后可能达到的内容 headroom，用于决定是否启用 tone mapping。
    var headroomMultiplier: Float {
        let contrastLift = exp2(max(contrast, 0) * 0.6)
        let tonalLift = 1
            + max(highlights, 0) * 0.5
            + max(shadows, 0) * 0.5
            + max(whites, 0) * 0.6
            + max(blacks, 0) * 0.6
        return exp2(exposure) * contrastLift * tonalLift
    }

    /// Metal shader 与保存/直方图的共享近似实现。
    func applying(to input: SIMD3<Float>, gain: Float = 0) -> SIMD3<Float> {
        var rgb = input * exp2(exposure)
        rgb *= exp2(gain)

        let sourceLuma = max(Self.luma(rgb), 1e-6)
        let contrastFactor = exp2(contrast * 0.6)
        let contrasted = max((sourceLuma - 0.18) * contrastFactor + 0.18, 0)
        rgb *= contrasted / sourceLuma

        let luma = max(contrasted, 1e-6)
        let shadowMask = 1 - Self.smoothstep(0, 0.75, luma)
        let highlightMask = Self.smoothstep(0.5, 1.5, luma)
        let whiteMask = Self.smoothstep(0.75, 1.5, luma)
        let blackMask = 1 - Self.smoothstep(0, 0.25, luma)
        let adjust = min(max(
            1
                + shadows * 0.5 * shadowMask
                + highlights * 0.5 * highlightMask
                + whites * 0.6 * whiteMask
                + blacks * 0.6 * blackMask,
            0.1
        ), 4)
        return rgb * adjust
    }

    private static func luma(_ rgb: SIMD3<Float>) -> Float {
        0.2627 * rgb.x + 0.6780 * rgb.y + 0.0593 * rgb.z
    }

    private static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
        return t * t * (3 - 2 * t)
    }
}
