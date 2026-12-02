import Foundation

/// 当前图像的对数亮度 / RGB 直方图（相对 SDR 白，单位 EV）。
struct ImageHistogram {
    static let binCount = 256

    let luminance: [Float]
    let red: [Float]
    let green: [Float]
    let blue: [Float]
    let minEV: Float
    let maxEV: Float
    let contentHeadroom: Float
}

/// 内容 / 显示 / 潜在 headroom，供 inspector 仪表展示。
struct HeadroomStats {
    let content: Float
    let display: Float
    let potential: Float
    /// 当前屏幕亮度（0...1）；不可读时为 nil。
    let brightness: Float?
}
