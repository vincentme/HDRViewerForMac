import AppKit

/// 悬浮控件的玻璃背景。
///
/// macOS 26+ 用 `NSGlassEffectView`（Liquid Glass），macOS 15 退回
/// `NSVisualEffectView` 的 HUD 毛玻璃。调用方只负责把内容叠在它上面，
/// 布局与主题不区分系统版本。
final class GlassSurfaceView: NSView {
    init(
        cornerRadius: CGFloat = 12,
        tint: NSColor? = nil,
        fallbackMaterial: NSVisualEffectView.Material = .hudWindow
    ) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true

        let effect: NSView
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = cornerRadius
            glass.tintColor = tint
            effect = glass
        } else {
            let visual = NSVisualEffectView()
            visual.material = fallbackMaterial
            visual.blendingMode = .withinWindow
            visual.state = .active
            visual.wantsLayer = true
            visual.layer?.cornerRadius = cornerRadius
            visual.layer?.masksToBounds = true
            effect = visual
        }

        effect.translatesAutoresizingMaskIntoConstraints = false
        addSubview(effect)
        NSLayoutConstraint.activate([
            effect.topAnchor.constraint(equalTo: topAnchor),
            effect.leadingAnchor.constraint(equalTo: leadingAnchor),
            effect.trailingAnchor.constraint(equalTo: trailingAnchor),
            effect.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }
}
