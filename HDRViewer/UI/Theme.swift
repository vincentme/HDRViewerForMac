import AppKit

/// 暗房 / 浅色两套界面的动态色板。
///
/// 静态色都用 `NSColor` 动态提供器，切换应用外观时自动重解析；
/// 直接写进 `CALayer` 的 CGColor 由各自视图在 `viewDidChangeEffectiveAppearance` 里刷新。
enum Theme {
    private static func dynamic(dark: NSColor, light: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    static let window = dynamic(
        dark: NSColor(srgbRed: 0.055, green: 0.055, blue: 0.063, alpha: 1),
        light: NSColor(srgbRed: 0.957, green: 0.949, blue: 0.937, alpha: 1)
    )

    /// 图片画布底色：不是纯黑/纯白，深色用炭灰、浅色用暖灰，让图像有“浮在表面”的层次。
    private static let darkCanvas = NSColor(srgbRed: 0.086, green: 0.086, blue: 0.094, alpha: 1)
    private static let lightCanvas = NSColor(srgbRed: 0.898, green: 0.882, blue: 0.859, alpha: 1)

    static let imageCanvas = dynamic(dark: darkCanvas, light: lightCanvas)

    static func imageCanvas(for appearance: NSAppearance) -> NSColor {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? darkCanvas : lightCanvas
    }

    static let hairline = dynamic(
        dark: NSColor.white.withAlphaComponent(0.075),
        light: NSColor.black.withAlphaComponent(0.08)
    )

    /// 侧栏 / 检查器玻璃的着色：深色压暗，浅色提亮。
    static let panelGlassTint = dynamic(
        dark: NSColor.black.withAlphaComponent(0.35),
        light: NSColor.white.withAlphaComponent(0.35)
    )

    /// 窗口底图（当前图像的模糊版）的压暗/提亮层。
    static let backdropDim = dynamic(
        dark: NSColor.black.withAlphaComponent(0.58),
        light: NSColor.white.withAlphaComponent(0.55)
    )

    /// 选中态与焦点色：浅色下用更深的蓝保证对比度。
    static let accent = dynamic(
        dark: NSColor(srgbRed: 0.33, green: 0.62, blue: 1.0, alpha: 1),
        light: NSColor(srgbRed: 0.04, green: 0.40, blue: 0.78, alpha: 1)
    )

    /// 侧栏行选中底色：深色用蓝底白字，浅色用浅蓝底深字。
    static let selectionFill = dynamic(
        dark: NSColor(srgbRed: 0.20, green: 0.47, blue: 0.92, alpha: 1),
        light: NSColor(srgbRed: 0.82, green: 0.89, blue: 0.99, alpha: 1)
    )

    /// 侧栏行失焦（窗口非 key）的选中底色：中性灰，与系统 source list 的
    /// 失焦选中一致；比压暗 accent 更可靠，两种外观下都保持可感知。
    static let selectionFillInactive = dynamic(
        dark: NSColor.white.withAlphaComponent(0.14),
        light: NSColor.black.withAlphaComponent(0.10)
    )

    static let thumbnailFill = dynamic(
        dark: NSColor.white.withAlphaComponent(0.045),
        light: NSColor.black.withAlphaComponent(0.05)
    )
}

/// 跟随外观的窗口底色视图；窗口/预览容器共用。
final class ThemedBackgroundView: NSView {
    var onAppearanceChange: (() -> Void)?
    /// 只有主窗口根视图设置；子视图不注册，拖放会落到根视图。
    var onDropURLs: (([URL]) -> Void)? {
        didSet {
            if onDropURLs == nil {
                unregisterDraggedTypes()
            } else {
                registerForDraggedTypes([.fileURL])
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    convenience init() {
        self.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = Theme.window.cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        onAppearanceChange?()
    }

    private func droppedURLs(_ sender: NSDraggingInfo) -> [URL] {
        sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        droppedURLs(sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = droppedURLs(sender)
        guard !urls.isEmpty else { return false }
        onDropURLs?(urls)
        return true
    }
}
