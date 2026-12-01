import Foundation

/// 基础观感调整；保存和实时显示共用同一组参数。
struct ImageAdjustments: Equatable {
    /// 曝光，单位 EV。
    var exposure: Float = 0
    /// 暗部提亮/压暗，-1...1。
    var shadows: Float = 0
    /// 高光提亮/回收，-1...1。
    var highlights: Float = 0

    static let identity = ImageAdjustments()

    var isIdentity: Bool {
        exposure == 0 && shadows == 0 && highlights == 0
    }

    func clamped() -> ImageAdjustments {
        ImageAdjustments(
            exposure: min(max(exposure, -3), 3),
            shadows: min(max(shadows, -1), 1),
            highlights: min(max(highlights, -1), 1)
        )
    }
}
