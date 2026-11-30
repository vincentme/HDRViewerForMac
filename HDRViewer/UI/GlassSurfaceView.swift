import AppKit

/// 悬浮控件的玻璃背景。
///
/// macOS 26+ 用 `NSGlassEffectView`（Liquid Glass），macOS 15 退回
/// `NSVisualEffectView` 的毛玻璃。调用方只负责把内容叠在它上面，
/// 布局与主题不区分系统版本。
final class GlassSurfaceView: NSView {
    private let effectView: NSView
    private let glassTintApplier: ((NSColor?) -> Void)?
    private let tintOverlay = NSView()

    /// 玻璃着色；动态色会在外观切换时重新解析。
    var tintColor: NSColor? {
        didSet { applyTint() }
    }

    init(
        cornerRadius: CGFloat = 12,
        tint: NSColor? = nil,
        fallbackMaterial: NSVisualEffectView.Material = .hudWindow
    ) {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = cornerRadius
            glass.tintColor = tint
            glassTintApplier = { glass.tintColor = $0 }
            effectView = glass
        } else {
            let visual = NSVisualEffectView()
            visual.material = fallbackMaterial
            visual.blendingMode = .withinWindow
            visual.state = .active
            visual.wantsLayer = true
            visual.layer?.cornerRadius = cornerRadius
            visual.layer?.masksToBounds = true
            glassTintApplier = nil
            effectView = visual
        }

        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        self.tintColor = tint

        effectView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(effectView)

        // macOS 15 的 NSVisualEffectView 不支持 tintColor，用一层同色叠加补齐。
        tintOverlay.wantsLayer = true
        tintOverlay.layer?.cornerRadius = cornerRadius
        tintOverlay.layer?.masksToBounds = true
        tintOverlay.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tintOverlay)

        NSLayoutConstraint.activate([
            effectView.topAnchor.constraint(equalTo: topAnchor),
            effectView.leadingAnchor.constraint(equalTo: leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: trailingAnchor),
            effectView.bottomAnchor.constraint(equalTo: bottomAnchor),

            tintOverlay.topAnchor.constraint(equalTo: topAnchor),
            tintOverlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            tintOverlay.trailingAnchor.constraint(equalTo: trailingAnchor),
            tintOverlay.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        applyTint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTint()
    }

    private func applyTint() {
        if let glassTintApplier {
            glassTintApplier(tintColor)
            tintOverlay.isHidden = true
        } else {
            tintOverlay.isHidden = false
            tintOverlay.layer?.backgroundColor = tintColor?.cgColor
        }
    }
}
