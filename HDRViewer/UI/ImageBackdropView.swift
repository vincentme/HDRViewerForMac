import AppKit
import CoreImage

/// 窗口最底层：当前图像的模糊放大版。
///
/// 侧栏、检查器与工具栏的玻璃会采样它，形成“图像在界面后面”的观感；
/// 预览本体仍是上层那张清晰的 Metal 图，色彩不受影响。
final class ImageBackdropView: NSView {
    private let imageLayerView = NSView()
    private let dimView = NSView()
    private let ciContext = CIContext(options: [.workingColorSpace: NSNull()])

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = Theme.window.cgColor

        imageLayerView.wantsLayer = true
        imageLayerView.layer?.contentsGravity = .resizeAspectFill
        imageLayerView.layer?.masksToBounds = true
        imageLayerView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageLayerView)

        // 压暗/提亮，保证侧栏/检查器文字对比度。
        dimView.wantsLayer = true
        dimView.layer?.backgroundColor = Theme.backdropDim.cgColor
        dimView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dimView)

        NSLayoutConstraint.activate([
            imageLayerView.topAnchor.constraint(equalTo: topAnchor),
            imageLayerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageLayerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            imageLayerView.bottomAnchor.constraint(equalTo: bottomAnchor),

            dimView.topAnchor.constraint(equalTo: topAnchor),
            dimView.leadingAnchor.constraint(equalTo: leadingAnchor),
            dimView.trailingAnchor.constraint(equalTo: trailingAnchor),
            dimView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.backgroundColor = Theme.window.cgColor
        dimView.layer?.backgroundColor = Theme.backdropDim.cgColor
    }

    func setImage(
        _ image: NSImage?,
        rotationQuarterTurns: Int = 0,
        animated: Bool = true
    ) {
        guard let image else {
            imageLayerView.layer?.contents = nil
            return
        }
        let displayImage = rotationQuarterTurns.normalizedQuarterTurns == 0
            ? image
            : image.rotatedByQuarterTurns(rotationQuarterTurns)
        guard let cgImage = displayImage.cgImage(
            forProposedRect: nil,
            context: nil,
            hints: nil
        ) else {
            return
        }
        // 模糊失败时退回原图，至少侧栏/检查器还能采样到颜色。
        let contents = blurredCGImage(from: cgImage) ?? cgImage

        if animated {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.28
            imageLayerView.layer?.add(transition, forKey: "backdrop")
        } else {
            imageLayerView.layer?.removeAnimation(forKey: "backdrop")
        }
        imageLayerView.layer?.contents = contents
    }

    private func blurredCGImage(from cgImage: CGImage) -> CGImage? {
        let source = CIImage(cgImage: cgImage)
        let blurred = source
            .clampedToExtent()
            .applyingGaussianBlur(sigma: 12)
            .cropped(to: source.extent)
        return ciContext.createCGImage(blurred, from: source.extent)
    }
}
