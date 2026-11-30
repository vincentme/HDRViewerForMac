import Foundation

/// 动画 / 多帧序列的时序信息（不含像素）。
///
/// 多页 TIFF、PDF 这类「有多个页面但没有帧时长」的内容，`delays` 为空，
/// 由 `FrameAnimation.defaultDelay` 兜底，等同于逐页翻看。
struct FrameAnimation: Equatable {
    /// 帧数，至少为 2。
    let count: Int
    /// 每帧显示时长（秒）；允许比 `count` 短，缺失的帧用默认值。
    let delays: [Double]
    /// 0 表示无限循环。
    let loopCount: Int

    static let defaultDelay: Double = 0.1

    init(count: Int, delays: [Double] = [], loopCount: Int = 0) {
        self.count = max(count, 1)
        self.delays = delays
        self.loopCount = loopCount
    }

    func delay(at index: Int) -> Double {
        guard index >= 0, index < delays.count else { return Self.defaultDelay }
        let value = delays[index]
        return value.isFinite && value > 0 ? value : Self.defaultDelay
    }

    var totalDuration: Double {
        (0..<count).reduce(0) { $0 + delay(at: $1) }
    }

    /// HUD 里的一行摘要，例如「24 帧 · 10.0 fps」。
    var summary: String {
        let duration = totalDuration
        guard duration > 0 else { return L10n.t("\(count) 帧", "\(count) frames") }
        return L10n.frameSummary(count: count, fps: Double(count) / duration)
    }
}
