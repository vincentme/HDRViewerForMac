import AppKit
import MetalKit

final class ImageViewController: NSViewController {
    var onActivate: (() -> Void)?

    private let metalView = InteractiveMTKView()
    private let previewView = NSImageView()
    private let hud = MetadataHUDView()
    private let messageLabel = NSTextField(labelWithString: "")

    private var renderer: ImageRenderer?
    private var lastMetadata: ImageMetadata?
    private var observerTokens: [NSObjectProtocol] = []

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor

        metalView.translatesAutoresizingMaskIntoConstraints = false
        metalView.colorPixelFormat = .rgba16Float
        metalView.framebufferOnly = true
        metalView.enableSetNeedsDisplay = true
        metalView.isPaused = true
        metalView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.addSubview(metalView)

        previewView.translatesAutoresizingMaskIntoConstraints = false
        previewView.imageScaling = .scaleProportionallyUpOrDown
        previewView.isHidden = true
        view.addSubview(previewView)

        hud.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hud)

        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        // 图像区背景恒为黑色，提示文字必须固定为浅色，否则在空状态下不可见。
        messageLabel.textColor = NSColor.white.withAlphaComponent(0.8)
        messageLabel.font = .systemFont(ofSize: 13)
        messageLabel.alignment = .center
        messageLabel.maximumNumberOfLines = 0
        messageLabel.lineBreakMode = .byWordWrapping
        view.addSubview(messageLabel)

        NSLayoutConstraint.activate([
            metalView.topAnchor.constraint(equalTo: view.topAnchor),
            metalView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            metalView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            metalView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            previewView.topAnchor.constraint(equalTo: view.topAnchor),
            previewView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            previewView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            previewView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            hud.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            hud.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16),
            hud.widthAnchor.constraint(greaterThanOrEqualToConstant: 360),
            hud.widthAnchor.constraint(lessThanOrEqualToConstant: 620),
            hud.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),

            messageLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            messageLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            messageLabel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -80)
        ])
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        guard let device = MTLCreateSystemDefaultDevice() else {
            showMessage("没有可用的 Metal 设备")
            return
        }

        guard let renderer = ImageRenderer(device: device) else {
            showMessage("Metal 管线初始化失败")
            return
        }

        self.renderer = renderer
        metalView.device = device
        metalView.delegate = renderer

        metalView.onZoom = { [weak self] factor in
            guard let self else { return }
            self.renderer?.zoom(by: factor)
            self.metalView.setNeedsDisplay(self.metalView.bounds)
        }
        metalView.onPan = { [weak self] delta in
            guard let self else { return }
            self.renderer?.pan(by: delta)
            self.metalView.setNeedsDisplay(self.metalView.bounds)
        }
        metalView.onReset = { [weak self] in
            guard let self else { return }
            self.renderer?.resetTransform()
            self.metalView.setNeedsDisplay(self.metalView.bounds)
        }
        metalView.onMouseDown = { [weak self] in
            self?.onActivate?()
        }

        if let layer = metalView.layer as? CAMetalLayer {
            layer.wantsExtendedDynamicRangeContent = true
            layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)
            layer.maximumDrawableCount = 3
            layer.displaySyncEnabled = true
        }

        updateHeadroom()
        registerScreenObservers()
    }

    deinit {
        observerTokens.forEach { NotificationCenter.default.removeObserver($0) }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        updateHeadroom()
    }

    private func registerScreenObservers() {
        let center = NotificationCenter.default
        observerTokens.append(center.addObserver(
            forName: NSWindow.didChangeScreenNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateHeadroom()
        })
        observerTokens.append(center.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateHeadroom()
        })
    }

    private func updateHeadroom() {
        let screen = view.window?.screen ?? NSScreen.main
        let current = Float(screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1.0)
        let potentialValue = screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? CGFloat(current)
        let potential = Float(potentialValue)

        renderer?.setDisplayHeadroom(max(current, 1.0))
        hud.setDisplayHeadroom(current, potential: potential)
        metalView.setNeedsDisplay(metalView.bounds)
    }

    func display(_ loaded: LoadedImage, fileName: String) {
        previewView.isHidden = true
        previewView.image = nil
        messageLabel.isHidden = true
        hud.isHidden = false
        lastMetadata = loaded.metadata
        hud.update(fileName: fileName, metadata: loaded.metadata)
        renderer?.setImage(loaded.image, metadata: loaded.metadata)
        metalView.setNeedsDisplay(metalView.bounds)
    }

    /// 慢解码格式的过渡预览；传 nil 隐藏。
    func showPreview(_ image: NSImage?) {
        guard let image else {
            previewView.isHidden = true
            previewView.image = nil
            return
        }
        previewView.image = image
        previewView.isHidden = false
    }

    /// 文件被改名/移动后只更新路径显示，不重新解码。
    func updateFileName(_ fileName: String) {
        guard let lastMetadata, !hud.isHidden else { return }
        hud.update(fileName: fileName, metadata: lastMetadata)
    }

    func setDebugInfoVisible(_ visible: Bool) {
        hud.setDebugInfoVisible(visible)
    }

    func showLoading(fileName: String) {
        messageLabel.isHidden = false
        messageLabel.stringValue = "正在解码 \(fileName)…"
        hud.isHidden = true
    }

    func showMessage(_ text: String) {
        previewView.isHidden = true
        previewView.image = nil
        messageLabel.isHidden = false
        messageLabel.stringValue = text
        hud.isHidden = true
    }

    func clear() {
        previewView.isHidden = true
        previewView.image = nil
        messageLabel.isHidden = false
        messageLabel.stringValue = "选择一张图像"
        hud.isHidden = true
        renderer?.clear()
        metalView.setNeedsDisplay(metalView.bounds)
    }
}
