import AppKit

/// A+B 方案的暗房色板：固定深色底 + 玻璃面板，避免系统亮色干扰 HDR 画面的判断。
///
/// 文字仍用语义色（`labelColor` 等），应用整体固定为深色外观，
/// 因此这些语义色会稳定解析成暗色方案下的值。
enum Theme {
    static let window = NSColor(srgbRed: 0.055, green: 0.055, blue: 0.063, alpha: 1)
    static let hairline = NSColor.white.withAlphaComponent(0.075)
    static let thumbnailFill = NSColor.white.withAlphaComponent(0.045)
    static let accent = NSColor(srgbRed: 0.33, green: 0.62, blue: 1.0, alpha: 1)
}
