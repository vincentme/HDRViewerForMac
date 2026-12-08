import AppKit
import CoreImage
import MetalKit
import QuartzCore

final class ImageViewController: NSViewController {
    var onActivate: (() -> Void)?

    private let metalView = InteractiveMTKView()
    private let previewView = NSImageView()
    private let hud = MetadataHUDView()
    private let playbackBar = PlaybackBarView()
    private let slideshowBar = SlideshowBarView()
    private let sdrToHDRProgress = SDRToHDRProgressView()
    private let messageLabel = EmptyStateView(
        font: .systemFont(ofSize: 13),
        color: NSColor.white.withAlphaComponent(0.8)
    )
    private let retryButton = NSButton(
        title: L10n.t("重试", "Retry"),
        target: nil,
        action: nil
    )
    private var retryAction: (() -> Void)?

    private var renderer: ImageRenderer?
    private var lastMetadata: ImageMetadata?
    private var lastImage: CIImage?
    private var isHUDVisible = false
    private var observerTokens: [NSObjectProtocol] = []
    private var sdrToHDRGainMap: SDRToHDRGainMap?
    private var sdrToHDRStrength: Float = 0
    private var displayedRotationQuarterTurns = 0
    private(set) var adjustments = ImageAdjustments.identity

    /// 直方图与 headroom 数据回传给右侧 inspector。
    var onInspectorStatsChanged: ((ImageHistogram?, HeadroomStats?) -> Void)?
    /// 缩放百分比变化（renderer 在 draw 时触发，主线程）。
    var onZoomPercentChange: ((Int) -> Void)?
    /// 图像区双击：已放大时回到适应；未放大时在适应 ↔ 1:1 间切换（目标模式由 MainViewController 决定）。
    var onDoubleClickImage: ((CGPoint) -> Void)?

    /// 从网格切回单张时重新请求一帧：MTKView 是 `enableSetNeedsDisplay` +
    /// paused 模式，隐藏期间不会自己重绘。
    func refreshDisplay() {
        metalView.needsDisplay = true
    }

    private func startTransitionDisplayLinkIfNeeded() {
        guard renderer?.isTransitioning == true, transitionLink == nil else { return }
        let link = view.displayLink(target: self, selector: #selector(stepTransition(_:)))
        link.add(to: .main, forMode: .common)
        transitionLink = link
    }

    @objc private func stepTransition(_ link: CADisplayLink) {
        metalView.setNeedsDisplay(metalView.bounds)
        if renderer?.isTransitioning != true {
            link.invalidate()
            transitionLink = nil
        }
    }

    private func stopTransitionDisplayLink() {
        transitionLink?.invalidate()
        transitionLink = nil
    }

    var onContextMenu: ((NSEvent) -> NSMenu?)?
    var onSlideshowPrevious: (() -> Void)?
    var onSlideshowNext: (() -> Void)?
    var onSlideshowTogglePause: (() -> Void)?
    var onSlideshowStop: (() -> Void)?
    var hasSDRToHDRGainMap: Bool { sdrToHDRGainMap != nil }
    var isHDRSource: Bool {
        guard let metadata = lastMetadata else { return false }
        return metadata.isRAW || metadata.contentHeadroom > 1.01
    }

    func exportCurrentImage(
        to url: URL,
        format: ImageExportFormat,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard let lastImage, let lastMetadata else {
            completion(.failure(ImageExportError.invalidImage))
            return
        }
        ImageExportService.shared.export(
            image: lastImage,
            orientation: lastMetadata.orientation,
            rotationQuarterTurns: currentRotationQuarterTurns,
            gainMap: sdrToHDRGainMap,
            strength: sdrToHDRStrength,
            adjustments: adjustments,
            format: format,
            to: url,
            completion: completion
        )
    }

    /// 当前是否偏离模式锚点（zoom ≠ 1）。
    var isImageZoomed: Bool { renderer?.isZoomed ?? false }
    /// 当前生效的缩放模式。
    var currentZoomMode: ViewPreferences.ZoomMode { renderer?.zoomMode ?? .fit }
    /// 当前图片的顺时针 90° 旋转次数。
    var currentRotationQuarterTurns: Int { displayedRotationQuarterTurns }

    func setRotationQuarterTurns(_ quarterTurns: Int, resetView: Bool = true) {
        displayedRotationQuarterTurns = quarterTurns.normalizedQuarterTurns
        renderer?.setRotation(quarterTurns, resetView: resetView)
        metalView.setNeedsDisplay(metalView.bounds)
    }
    private var currentHistogram: ImageHistogram?
    private var contentHeadroom: Float = 1
    private var displayHeadroom: Float = 1
    private var potentialHeadroom: Float = 1
    private var displayBrightness: Float?
    private var brightnessTimer: Timer?
    private var histogramToken: UInt64 = 0
    private var histogramBase: HistogramBase?
    private var histogramWorkItem: DispatchWorkItem?
    private let histogramQueue = DispatchQueue(label: "com.yunlu.HDRViewer.histogram", qos: .userInitiated)
    private let histogramColorSpace = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)
    private lazy var histogramContext: CIContext? = {
        guard let space = histogramColorSpace else { return nil }
        return CIContext(options: [
            .workingColorSpace: space,
            .outputColorSpace: space,
            .cacheIntermediates: false
        ])
    }()

    // 动画/多帧
    private var player: AnimationPlayer?
    private var frameProvider: FrameProvider?
    private let frameCache = FrameCache(budgetBytes: DerivedMemoryBudget.frameBytes())
    /// 单帧解码串行队列：`FrameProvider` 不保证线程安全，同时避免阻塞主线程。
    private let frameQueue = DispatchQueue(label: "com.yunlu.HDRViewer.frames", qos: .userInitiated)
    /// 递增令牌，用来丢弃已经过期的帧解码结果。
    private var frameToken = 0
    /// 播放条出现时把 HUD 抬高，避免两者在小窗口里重叠。
    private var hudBottomConstraint: NSLayoutConstraint?
    /// 胶片条悬浮时，播放条与 HUD 要让出的底部空间。
    private var playbackBarBottomConstraint: NSLayoutConstraint?
    private var slideshowBarBottomConstraint: NSLayoutConstraint?
    private var bottomOverlayInset: CGFloat = 0
    private var topOverlayInset: CGFloat = 0
    private var transitionLink: CADisplayLink?
    private var isSlideshowBarActive = false
    private var slideshowBarPaused = false
    private var slideshowHideTimer: Timer?
    private var slideshowBarVisibilityToken = 0

    override func loadView() {
        let root = CanvasRootView()
        root.onAppearanceChange = { [weak self] in self?.handleAppearanceChange() }
        root.onContextMenu = { [weak self] event in self?.onContextMenu?(event) }
        root.onMouseMoved = { [weak self] in self?.handleMouseMoved() }
        view = root
        view.wantsLayer = true
        applyBackground(ViewPreferences.background)

        metalView.translatesAutoresizingMaskIntoConstraints = false
        metalView.setAccessibilityRole(.image)
        metalView.setAccessibilityLabel(L10n.t("图像预览", "Image preview"))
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

        playbackBar.translatesAutoresizingMaskIntoConstraints = false
        playbackBar.isHidden = true
        playbackBar.onToggle = { [weak self] in
            self?.togglePlayback()
        }
        playbackBar.onSeek = { [weak self] index in
            self?.seekToFrame(index)
        }
        view.addSubview(playbackBar)

        slideshowBar.translatesAutoresizingMaskIntoConstraints = false
        slideshowBar.isHidden = true
        slideshowBar.alphaValue = 0
        slideshowBar.onPrevious = { [weak self] in self?.onSlideshowPrevious?() }
        slideshowBar.onTogglePause = { [weak self] in self?.onSlideshowTogglePause?() }
        slideshowBar.onNext = { [weak self] in self?.onSlideshowNext?() }
        slideshowBar.onStop = { [weak self] in self?.onSlideshowStop?() }
        view.addSubview(slideshowBar)

        sdrToHDRProgress.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(sdrToHDRProgress)

        // 图像区背景恒为黑色，提示文字必须固定为浅色，否则在空状态下不可见。
        view.addSubview(messageLabel)

        retryButton.isBordered = true
        retryButton.bezelStyle = .rounded
        retryButton.controlSize = .small
        retryButton.target = self
        retryButton.action = #selector(retryDecode)
        retryButton.isHidden = true
        retryButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(retryButton)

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
            hud.widthAnchor.constraint(greaterThanOrEqualToConstant: 360),
            hud.widthAnchor.constraint(lessThanOrEqualToConstant: 620),
            hud.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),

            playbackBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            playbackBar.widthAnchor.constraint(equalToConstant: 420),

            slideshowBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            slideshowBar.widthAnchor.constraint(equalToConstant: 300),

            sdrToHDRProgress.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            sdrToHDRProgress.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            sdrToHDRProgress.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
            sdrToHDRProgress.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),

            messageLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            messageLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            messageLabel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -80),

            retryButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            retryButton.topAnchor.constraint(equalTo: messageLabel.bottomAnchor, constant: 12)
        ])

        let playbackBottom = playbackBar.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16)
        playbackBottom.isActive = true
        playbackBarBottomConstraint = playbackBottom

        let slideshowBottom = slideshowBar.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16)
        slideshowBottom.isActive = true
        slideshowBarBottomConstraint = slideshowBottom

        let hudBottom = hud.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16)
        hudBottom.isActive = true
        hudBottomConstraint = hudBottom
    }

    /// 浮在预览底部的胶片条需要多高，播放条与 HUD 就抬高多少；
    /// fit 模式的图像构图同样要为它让出底部空间。
    func setBottomOverlayInset(_ inset: CGFloat) {
        bottomOverlayInset = inset
        renderer?.setBottomInset(inset)
        updateBottomInsets()
        metalView.setNeedsDisplay(metalView.bounds)
    }

    /// 沉浸模式过渡时顶部让出的高度；由渲染器计入 fit 构图，避免视图高度瞬变。
    func setTopOverlayInset(_ inset: CGFloat) {
        topOverlayInset = inset
        renderer?.setTopInset(inset)
        metalView.setNeedsDisplay(metalView.bounds)
    }

    var currentBottomOverlayInset: CGFloat { bottomOverlayInset }
    var currentTopOverlayInset: CGFloat { topOverlayInset }

    /// 幻灯片开始 / 停止时控制底部悬浮条；播放中鼠标移动会重新唤出。
    func setSlideshowActive(_ active: Bool) {
        guard isSlideshowBarActive != active else { return }
        isSlideshowBarActive = active
        if active {
            stopPlayback()
            setPlaybackBarVisible(false)
            updateBottomInsets()
            showSlideshowBar()
        } else {
            slideshowBarPaused = false
            hideSlideshowBar(immediately: true)
            updateBottomInsets()
        }
    }

    func updateSlideshowBar(index: Int, count: Int, isPaused: Bool) {
        slideshowBar.update(index: index, count: count, isPaused: isPaused)
        slideshowBarPaused = isPaused
        guard isSlideshowBarActive else { return }
        if isPaused {
            showSlideshowBar(autoHide: false)
        } else if !slideshowBar.isHidden, slideshowHideTimer == nil {
            // 只在控制条刚重新显示 / 从暂停恢复时启动计时；
            // 每次切图都会更新进度，不能在这里重置，否则短间隔下永远不隐藏。
            scheduleSlideshowAutoHide()
        }
    }

    private func showSlideshowBar(autoHide: Bool = true) {
        guard isSlideshowBarActive else { return }
        slideshowBarVisibilityToken &+= 1
        slideshowHideTimer?.invalidate()
        slideshowHideTimer = nil
        slideshowBar.isHidden = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            context.allowsImplicitAnimation = true
            slideshowBar.animator().alphaValue = 1
        }
        if autoHide, !slideshowBarPaused {
            scheduleSlideshowAutoHide()
        }
    }

    private func hideSlideshowBar(immediately: Bool) {
        slideshowHideTimer?.invalidate()
        slideshowHideTimer = nil
        slideshowBarVisibilityToken &+= 1
        let token = slideshowBarVisibilityToken
        guard !slideshowBar.isHidden else { return }

        guard !immediately else {
            slideshowBar.alphaValue = 0
            slideshowBar.isHidden = true
            updateBottomInsets()
            return
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            context.allowsImplicitAnimation = true
            slideshowBar.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            guard let self, self.slideshowBarVisibilityToken == token else { return }
            self.slideshowBar.isHidden = true
            self.updateBottomInsets()
        }
    }

    private func scheduleSlideshowAutoHide() {
        slideshowHideTimer?.invalidate()
        slideshowHideTimer = nil
        guard isSlideshowBarActive, !slideshowBarPaused else { return }
        let timer = Timer(timeInterval: 3, repeats: false) { [weak self] _ in
            self?.autoHideSlideshowBarIfNeeded()
        }
        RunLoop.main.add(timer, forMode: .common)
        slideshowHideTimer = timer
    }

    private func autoHideSlideshowBarIfNeeded() {
        guard isSlideshowBarActive, !slideshowBarPaused else { return }
        if isMouseInsideSlideshowBar() {
            scheduleSlideshowAutoHide()
            return
        }
        hideSlideshowBar(immediately: false)
    }

    private func isMouseInsideSlideshowBar() -> Bool {
        guard let window = view.window, !slideshowBar.isHidden else { return false }
        let point = slideshowBar.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return slideshowBar.bounds.contains(point)
    }

    private func handleMouseMoved() {
        guard isSlideshowBarActive else { return }
        if slideshowBar.isHidden || slideshowBar.alphaValue < 0.99 {
            showSlideshowBar()
        } else if !slideshowBarPaused {
            scheduleSlideshowAutoHide()
        }
    }

    /// 播放条出现时 HUD 再抬高一档；两者都叠加胶片条的悬浮高度。
    private func updateBottomInsets() {
        let hasBottomBar = isSlideshowBarActive || !playbackBar.isHidden
        let hudBase: CGFloat = hasBottomBar ? 60 : 16
        hudBottomConstraint?.constant = -(hudBase + bottomOverlayInset)
        playbackBarBottomConstraint?.constant = -(16 + bottomOverlayInset)
        slideshowBarBottomConstraint?.constant = -(16 + bottomOverlayInset)
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        guard let device = MTLCreateSystemDefaultDevice() else {
            showMessage(L10n.t("没有可用的 Metal 设备", "No Metal device available"))
            return
        }

        guard let renderer = ImageRenderer(device: device) else {
            showMessage(L10n.t("Metal 管线初始化失败", "Metal pipeline initialization failed"))
            return
        }

        self.renderer = renderer
        // 容器可能在 renderer 就绪前就推过 inset（loadView 顺序），这里兜底同步一次。
        renderer.setBottomInset(bottomOverlayInset)
        renderer.onZoomPercentChange = { [weak self] percent in
            self?.onZoomPercentChange?(percent)
        }
        renderer.onTextureReady = { [weak self] in
            guard let self else { return }
            self.metalView.setNeedsDisplay(self.metalView.bounds)
            self.startTransitionDisplayLinkIfNeeded()
        }
        renderer.onTransitionFinished = { [weak self] in
            self?.stopTransitionDisplayLink()
        }
        metalView.device = device
        metalView.delegate = renderer

        metalView.onZoom = { [weak self] factor, anchor in
            guard let self else { return }
            self.renderer?.zoom(by: factor, anchorInView: anchor, viewSize: self.metalView.bounds.size)
            self.metalView.setNeedsDisplay(self.metalView.bounds)
        }
        metalView.onPan = { [weak self] delta in
            guard let self else { return }
            self.renderer?.pan(by: delta)
            self.metalView.setNeedsDisplay(self.metalView.bounds)
        }
        metalView.onDoubleClick = { [weak self] anchor in
            self?.onDoubleClickImage?(anchor)
        }
        metalView.onMouseDown = { [weak self] in
            self?.onActivate?()
        }
        metalView.onContextMenu = { [weak self] event in
            self?.onContextMenu?(event)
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
        brightnessTimer?.invalidate()
        transitionLink?.invalidate()
        slideshowHideTimer?.invalidate()
        observerTokens.forEach { NotificationCenter.default.removeObserver($0) }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.acceptsMouseMovedEvents = true
        updateHeadroom()
        startBrightnessTimer()
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        stopTransitionDisplayLink()
        slideshowHideTimer?.invalidate()
        slideshowHideTimer = nil
        brightnessTimer?.invalidate()
        brightnessTimer = nil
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

    private func startBrightnessTimer() {
        brightnessTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.updateHeadroom()
        }
        RunLoop.main.add(timer, forMode: .common)
        brightnessTimer = timer
    }

    private func updateHeadroom() {
        let screen = view.window?.screen ?? NSScreen.main
        let current = Float(screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1.0)
        let potentialValue = screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? CGFloat(current)
        let potential = Float(potentialValue)
        let brightness = DisplayBrightness.forScreen(screen)

        let nextDisplay = max(current, 1.0)
        guard nextDisplay != displayHeadroom
            || potential != potentialHeadroom
            || brightness != displayBrightness
        else { return }

        displayHeadroom = nextDisplay
        potentialHeadroom = potential
        displayBrightness = brightness
        renderer?.setDisplayHeadroom(displayHeadroom)
        hud.setDisplayHeadroom(displayHeadroom, brightness: displayBrightness)
        notifyStats()
        metalView.setNeedsDisplay(metalView.bounds)
    }

    private func notifyStats() {
        let stats = lastMetadata.map { _ in
            HeadroomStats(
                content: contentHeadroom,
                display: displayHeadroom,
                potential: potentialHeadroom,
                brightness: displayBrightness
            )
        }
        onInspectorStatsChanged?(currentHistogram, stats)
    }

    private struct HistogramBase {
        let width: Int
        let height: Int
        let pixels: [Float]
    }

    /// 异步算一张小图的 log 亮度直方图；换图时用 token 丢弃旧结果。
    /// 调整 slider 只重算 bin，不重复渲染 CIImage；高频拖动只保留最后一帧。
    private func scheduleHistogram(
        for image: CIImage,
        orientation: CGImagePropertyOrientation,
        contentHeadroom: Float,
        gainMap: SDRToHDRGainMap? = nil,
        strength: Float = 0,
        adjustments: ImageAdjustments = .identity
    ) {
        histogramToken &+= 1
        let token = histogramToken
        histogramWorkItem?.cancel()

        let cachedBase = histogramBase
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let base: HistogramBase
            if let cachedBase {
                base = cachedBase
            } else if let rendered = self.renderHistogramBase(from: image, orientation: orientation) {
                base = rendered
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.histogramToken == token else { return }
                    self.histogramBase = rendered
                }
            } else {
                return
            }

            guard let histogram = self.makeHistogram(
                from: base,
                contentHeadroom: contentHeadroom,
                gainMap: gainMap,
                strength: strength,
                adjustments: adjustments
            ) else { return }

            DispatchQueue.main.async { [weak self] in
                guard let self, self.histogramToken == token else { return }
                self.currentHistogram = histogram
                self.notifyStats()
            }
        }
        histogramWorkItem = workItem
        histogramQueue.asyncAfter(deadline: .now() + 0.03, execute: workItem)
    }

    private func renderHistogramBase(
        from image: CIImage,
        orientation: CGImagePropertyOrientation
    ) -> HistogramBase? {
        guard let context = histogramContext, let colorSpace = histogramColorSpace else { return nil }
        let oriented = image.oriented(forExifOrientation: Int32(orientation.rawValue))
        let extent = oriented.extent
        guard extent.width > 0, extent.height > 0 else { return nil }

        let maxDimension: CGFloat = 128
        let scale = min(1, maxDimension / max(extent.width, extent.height))
        let width = max(1, Int((extent.width * scale).rounded()))
        let height = max(1, Int((extent.height * scale).rounded()))
        let scaled = oriented.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let translated = scaled.transformed(by: CGAffineTransform(
            translationX: -scaled.extent.minX,
            y: -scaled.extent.minY
        ))
        let bounds = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))

        var pixels = [Float](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            context.render(
                translated,
                toBitmap: base,
                rowBytes: width * 4 * MemoryLayout<Float>.size,
                bounds: bounds,
                format: .RGBAf,
                colorSpace: colorSpace
            )
        }
        return HistogramBase(width: width, height: height, pixels: pixels)
    }

    private func makeHistogram(
        from base: HistogramBase,
        contentHeadroom: Float,
        gainMap: SDRToHDRGainMap?,
        strength: Float,
        adjustments: ImageAdjustments
    ) -> ImageHistogram? {
        let width = base.width
        let height = base.height
        let pixels = base.pixels
        guard width > 0, height > 0 else { return nil }

        let minEV: Float = -8
        let maxEV = max(Float(4), log2(max(contentHeadroom, 1)) + 0.5)
        let span = max(maxEV - minEV, 0.001)
        var luminanceBins = [Float](repeating: 0, count: ImageHistogram.binCount)
        var redBins = [Float](repeating: 0, count: ImageHistogram.binCount)
        var greenBins = [Float](repeating: 0, count: ImageHistogram.binCount)
        var blueBins = [Float](repeating: 0, count: ImageHistogram.binCount)

        func binIndex(for value: Float) -> Int {
            guard value > 1e-6 else { return 0 }
            let ev = log2(value)
            let normalized = min(max((ev - minEV) / span, 0), 0.9999)
            return min(Int(normalized * Float(ImageHistogram.binCount)), ImageHistogram.binCount - 1)
        }

        let gainWidth = gainMap?.width ?? 0
        let gainHeight = gainMap?.height ?? 0
        let gainScale = (gainMap?.qmax ?? 0) * min(max(strength, 0), 1)

        func accumulate(gainValues: UnsafeBufferPointer<UInt16>?) {
            for y in 0..<height {
                for x in 0..<width {
                    let index = (y * width + x) * 4
                    let alpha = pixels[index + 3]
                    guard alpha > 0 else { continue }

                    let base = SIMD3<Float>(
                        max(pixels[index], 0),
                        max(pixels[index + 1], 0),
                        max(pixels[index + 2], 0)
                    )
                    var gain: Float = 0
                    if let gainValues, gainWidth > 0, gainHeight > 0, gainScale > 0 {
                        let gx = min(gainWidth - 1, max(0, Int(Float(x) / Float(width) * Float(gainWidth))))
                        let gy = min(gainHeight - 1, max(0, Int(Float(y) / Float(height) * Float(gainHeight))))
                        gain = Float(Float16(bitPattern: gainValues[gy * gainWidth + gx])) * gainScale
                    }
                    let adjusted = adjustments.applying(to: base, gain: gain)
                    let r = adjusted.x
                    let g = adjusted.y
                    let b = adjusted.z

                    redBins[binIndex(for: r)] += 1
                    greenBins[binIndex(for: g)] += 1
                    blueBins[binIndex(for: b)] += 1

                    let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    luminanceBins[binIndex(for: luminance)] += 1
                }
            }
        }

        if let data = gainMap?.data,
           gainWidth > 0,
           gainHeight > 0,
           gainScale > 0,
           data.count >= gainWidth * gainHeight * MemoryLayout<UInt16>.stride {
            data.withUnsafeBytes { raw in
                let values = raw.bindMemory(to: UInt16.self)
                accumulate(gainValues: UnsafeBufferPointer(start: values.baseAddress, count: gainWidth * gainHeight))
            }
        } else {
            accumulate(gainValues: nil)
        }

        return ImageHistogram(
            luminance: luminanceBins,
            red: redBins,
            green: greenBins,
            blue: blueBins,
            minEV: minEV,
            maxEV: maxEV,
            contentHeadroom: contentHeadroom
        )
    }

    func display(
        _ loaded: LoadedImage,
        fileName: String,
        resetView: Bool = true,
        resetAdjustments: Bool = true,
        transition: SlideshowTransition? = nil,
        rotationQuarterTurns: Int = 0
    ) {
        previewView.isHidden = true
        previewView.image = nil
        messageLabel.isHidden = true
        retryButton.isHidden = true
        retryAction = nil
        metalView.setAccessibilityLabel(fileName)
        hud.update(fileName: fileName, metadata: loaded.metadata)
        lastMetadata = loaded.metadata
        lastImage = loaded.image
        displayedRotationQuarterTurns = rotationQuarterTurns.normalizedQuarterTurns
        hud.isHidden = !isHUDVisible
        sdrToHDRGainMap = nil
        sdrToHDRStrength = 0
        if resetAdjustments {
            adjustments = .identity
        }
        histogramToken &+= 1
        histogramWorkItem?.cancel()
        histogramBase = nil
        currentHistogram = nil
        _ = refreshContentHeadroom()
        updateHeadroom()
        scheduleHistogram(
            for: loaded.image,
            orientation: loaded.metadata.orientation,
            contentHeadroom: contentHeadroom,
            adjustments: adjustments
        )
        // 大图代理升级到全尺寸时不能重置缩放/平移，否则用户刚切到 1:1 会被弹回适应窗口。
        renderer?.setTransition(transition)
        renderer?.setImage(
            loaded.image,
            metadata: loaded.metadata,
            resetView: resetView,
            rotationQuarterTurns: rotationQuarterTurns
        )
        renderer?.setAdjustments(adjustments)
        metalView.setNeedsDisplay(metalView.bounds)

        configurePlayback(for: loaded, fileName: fileName)
    }

    /// 应用 GMNet 生成的 gain map；强度改变只更新 shader uniform，不重新推理。
    func applySDRToHDR(_ gainMap: SDRToHDRGainMap, strength: Float) {
        sdrToHDRGainMap = gainMap
        sdrToHDRStrength = ViewPreferences.quantizedSDRToHDRStrength(strength)
        renderer?.setSDRToHDRGainMap(
            gainMap.data,
            width: gainMap.width,
            height: gainMap.height,
            qmax: gainMap.qmax,
            strength: sdrToHDRStrength
        )
        _ = refreshContentHeadroom()
        scheduleCurrentHistogram()
        notifyStats()
        metalView.setNeedsDisplay(metalView.bounds)
    }

    func setSDRToHDRStrength(_ strength: Float) {
        guard let gainMap = sdrToHDRGainMap else { return }
        sdrToHDRStrength = ViewPreferences.quantizedSDRToHDRStrength(strength)
        renderer?.setSDRToHDRStrength(sdrToHDRStrength, qmax: gainMap.qmax)
        _ = refreshContentHeadroom()
        scheduleCurrentHistogram()
        notifyStats()
        metalView.setNeedsDisplay(metalView.bounds)
    }

    func clearSDRToHDR() {
        sdrToHDRGainMap = nil
        sdrToHDRStrength = 0
        renderer?.clearSDRToHDR()
        _ = refreshContentHeadroom()
        scheduleCurrentHistogram()
        notifyStats()
        metalView.setNeedsDisplay(metalView.bounds)
    }

    /// 内存缓存上限变化时同步动画帧缓存预算。
    func applyMemoryBudget() {
        frameCache.applyBudget(DerivedMemoryBudget.frameBytes())
    }

    /// SDR→HDR 推理期间在图像上方显示不确定进度提示。
    /// 推理没有进度回调，只能表示“正在处理”，不猜测百分比。
    func setSDRToHDRProcessing(_ processing: Bool) {
        sdrToHDRProgress.setProcessing(processing)
    }

    func setAdjustments(_ adjustments: ImageAdjustments) {
        self.adjustments = adjustments.clamped()
        renderer?.setAdjustments(self.adjustments)
        _ = refreshContentHeadroom()
        scheduleCurrentHistogram()
        notifyStats()
        metalView.setNeedsDisplay(metalView.bounds)
    }

    @discardableResult
    private func refreshContentHeadroom() -> Float {
        let base = max(lastMetadata?.contentHeadroom ?? 1, 1)
        let gain = sdrToHDRGainMap.map {
            max(powf(2, $0.qmax * sdrToHDRStrength), 1)
        } ?? 1
        contentHeadroom = max(1, max(base, gain) * adjustments.headroomMultiplier)
        let hasOverride = sdrToHDRGainMap != nil || !adjustments.isIdentity
        hud.setContentHeadroomOverride(hasOverride ? contentHeadroom : nil)
        return contentHeadroom
    }

    private func scheduleCurrentHistogram() {
        guard let lastImage, let lastMetadata else { return }
        scheduleHistogram(
            for: lastImage,
            orientation: lastMetadata.orientation,
            contentHeadroom: contentHeadroom,
            gainMap: sdrToHDRGainMap,
            strength: sdrToHDRStrength,
            adjustments: adjustments
        )
    }

    // MARK: - 动画播放

    private func configurePlayback(for loaded: LoadedImage, fileName: String) {
        stopPlayback()
        frameCache.removeAll()
        frameToken &+= 1

        guard let animation = loaded.metadata.animation, let provider = loaded.frames else {
            frameProvider = nil
            setPlaybackBarVisible(false)
            hud.setPlaybackFrame(nil)
            return
        }

        frameProvider = provider
        frameCache.store(loaded.image, for: 0)

        let player = AnimationPlayer(animation: animation)
        player.onFrameChange = { [weak self] index in
            self?.showFrame(index)
        }
        self.player = player

        NSLog("[HDRViewer] animation \(fileName) frames=\(animation.count) delay=\(String(format: "%.0f", animation.delay(at: 0) * 1000))ms loop=\(animation.loopCount)")
        playbackBar.configure(frameCount: animation.count, animation: animation)
        setPlaybackBarVisible(true)
        hud.setPlaybackFrame(0)

        // 打开即播放：与常见看图工具一致，用户可以空格暂停。
        player.play()
        playbackBar.update(index: 0, animation: animation, isPlaying: player.isPlaying)
    }

    private func setPlaybackBarVisible(_ visible: Bool) {
        playbackBar.isHidden = !visible || isSlideshowBarActive
        updateBottomInsets()
    }

    private func stopPlayback() {
        player?.onFrameChange = nil
        player?.pause()
        player = nil
    }

    func togglePlayback() {
        guard let player else { return }
        player.toggle()
        updatePlaybackBar()
    }

    func stepFrame(by delta: Int) {
        guard let player else { return }
        player.step(by: delta)
        updatePlaybackBar()
    }

    func seekToFrame(_ index: Int) {
        guard let player else { return }
        player.seek(to: index)
        updatePlaybackBar()
    }

    var isAnimated: Bool { player != nil }

    private func updatePlaybackBar() {
        guard let player else { return }
        playbackBar.update(
            index: player.currentIndex,
            animation: player.animation,
            isPlaying: player.isPlaying
        )
    }

    private func showFrame(_ index: Int) {
        guard let provider = frameProvider, let metadata = lastMetadata else { return }

        frameToken &+= 1
        let token = frameToken

        if let cached = frameCache.image(for: index) {
            applyFrame(cached, index: index, metadata: metadata)
            return
        }

        frameQueue.async { [weak self] in
            guard let self else { return }
            do {
                let image = try provider.frame(at: index)
                self.frameCache.store(image, for: index)
                DispatchQueue.main.async {
                    guard self.frameToken == token else { return }
                    self.applyFrame(image, index: index, metadata: metadata)
                }
            } catch {
                NSLog("[HDRViewer] frame \(index) decode failed: \(error.localizedDescription)")
            }
        }
    }

    /// 提前解下一帧放进缓存，播放时不必等解码。
    private func prefetchFrame(_ index: Int) {
        guard let provider = frameProvider, player != nil else { return }
        let count = provider.frameCount
        guard count > 1 else { return }
        let target = index % count
        guard frameCache.image(for: target) == nil else { return }

        frameQueue.async { [weak self] in
            guard let self else { return }
            guard let image = try? provider.frame(at: target) else { return }
            self.frameCache.store(image, for: target)
        }
    }

    private func applyFrame(_ image: CIImage, index: Int, metadata: ImageMetadata) {
        #if DEBUG
        if index == 0 {
            NSLog("[HDRViewer] animation loop restart")
        }
        #endif
        renderer?.setImage(
            image,
            metadata: metadata,
            resetView: false,
            rotationQuarterTurns: currentRotationQuarterTurns
        )
        metalView.setNeedsDisplay(metalView.bounds)
        hud.setPlaybackFrame(index)
        updatePlaybackBar()
        // 解码完成后立刻备好下一帧，让播放节奏只受显示延迟影响。
        prefetchFrame(index + 1)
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
        metalView.setAccessibilityLabel(fileName)
        guard let lastMetadata, !hud.isHidden else { return }
        hud.update(fileName: fileName, metadata: lastMetadata)
    }

    func setDebugInfoVisible(_ visible: Bool) {
        isHUDVisible = visible
        hud.setDebugInfoVisible(visible)
        hud.isHidden = !visible || lastMetadata == nil
    }

    func setSDRToHDRDebugInfo(_ info: String?) {
        hud.setSDRToHDRDebugInfo(info)
    }

    func setZoomMode(_ mode: ViewPreferences.ZoomMode, anchor: CGPoint? = nil) {
        renderer?.setZoomMode(mode, anchorInView: anchor, viewSize: metalView.bounds.size)
        metalView.setNeedsDisplay(metalView.bounds)
    }

    /// 键盘/菜单缩放：以视图中心为锚点（视图中心内容保持不动）。
    func applyZoom(_ factor: CGFloat) {
        renderer?.zoomFromCenter(by: factor, viewSize: metalView.bounds.size)
        metalView.setNeedsDisplay(metalView.bounds)
    }

    /// 图像视图可能被分栏项固定成创建时的外观，优先取窗口当前外观。
    private var resolvedAppearance: NSAppearance {
        view.window?.effectiveAppearance ?? NSApp.effectiveAppearance
    }

    func applyBackground(_ style: ViewPreferences.Background) {
        let color = resolvedBackgroundColor(style)
        view.layer?.backgroundColor = color.cgColor

        let srgb = color.usingColorSpace(.sRGB) ?? color
        metalView.clearColor = MTLClearColor(
            red: Double(srgb.redComponent),
            green: Double(srgb.greenComponent),
            blue: Double(srgb.blueComponent),
            alpha: 1
        )
        metalView.setNeedsDisplay(metalView.bounds)
    }

    private func resolvedBackgroundColor(_ style: ViewPreferences.Background) -> NSColor {
        switch style {
        case .adaptive: return Theme.imageCanvas(for: resolvedAppearance)
        case .black: return .black
        case .white: return .white
        case .gray: return .systemGray
        case .custom: return ViewPreferences.customColor
        }
    }

    /// 主题切换时只重算跟随主题的画布；显式白/灰/黑/自定义保持不动。
    private func handleAppearanceChange() {
        guard isViewLoaded, ViewPreferences.background == .adaptive else { return }
        applyBackground(.adaptive)
        if !messageLabel.isHidden {
            updateMessageColor()
        }
    }

    /// 由外层根视图的外观变化回调触发，保证跟随主题的画布与提示文字同步。
    func refreshThemeAppearance() {
        handleAppearanceChange()
    }

    /// 浅色背景下用深色提示文字，避免白字看不见。在显示消息时调用，
    /// 不在 loadView 阶段改 textColor（那会触发布局死锁）。
    private func updateMessageColor() {
        let brightness: CGFloat
        switch ViewPreferences.background {
        case .white: brightness = 1
        case .gray: brightness = 0.5
        case .black: brightness = 0
        case .adaptive:
            brightness = resolvedAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 0.1 : 0.9
        case .custom:
            let color = ViewPreferences.customColor.usingColorSpace(.sRGB) ?? ViewPreferences.customColor
            brightness = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
        }
        messageLabel.textColor = brightness > 0.6
            ? NSColor.black.withAlphaComponent(0.75)
            : NSColor.white.withAlphaComponent(0.8)
    }

    /// `clearingStaleFrame` 为 true 时先清掉上一张的 Metal 纹理，
    /// 避免慢解码期间一直显示旧图；幻灯片转场需要旧纹理，调用方会关闭该参数。
    func showLoading(fileName: String, clearingStaleFrame: Bool = false) {
        stopPlayback()
        frameProvider = nil
        setPlaybackBarVisible(false)
        if clearingStaleFrame, previewView.isHidden {
            renderer?.clear()
            metalView.setNeedsDisplay(metalView.bounds)
        }
        messageLabel.isHidden = false
        messageLabel.text = L10n.decoding(fileName)
        retryButton.isHidden = true
        retryAction = nil
        updateMessageColor()
        hud.isHidden = true
    }

    func showMessage(_ text: String, retry: (() -> Void)? = nil) {
        stopPlayback()
        frameProvider = nil
        setPlaybackBarVisible(false)
        previewView.isHidden = true
        previewView.image = nil
        messageLabel.isHidden = false
        messageLabel.text = text
        retryAction = retry
        retryButton.isHidden = retry == nil
        updateMessageColor()
        hud.isHidden = true
        hud.setContentHeadroomOverride(nil)
        lastMetadata = nil
        lastImage = nil
        sdrToHDRGainMap = nil
        sdrToHDRStrength = 0
        contentHeadroom = 1
        histogramToken &+= 1
        histogramWorkItem?.cancel()
        histogramBase = nil
        currentHistogram = nil
        notifyStats()
    }

    @objc private func retryDecode() {
        retryAction?()
    }

    func clear() {
        stopPlayback()
        frameProvider = nil
        setPlaybackBarVisible(false)
        previewView.isHidden = true
        previewView.image = nil
        messageLabel.isHidden = false
        messageLabel.text = L10n.t("选择一张图像", "Select an image")
        retryButton.isHidden = true
        retryAction = nil
        updateMessageColor()
        hud.isHidden = true
        hud.setContentHeadroomOverride(nil)
        lastMetadata = nil
        lastImage = nil
        sdrToHDRGainMap = nil
        sdrToHDRStrength = 0
        adjustments = .identity
        displayedRotationQuarterTurns = 0
        contentHeadroom = 1
        histogramToken &+= 1
        histogramWorkItem?.cancel()
        histogramBase = nil
        currentHistogram = nil
        notifyStats()
        renderer?.clear()
        metalView.setNeedsDisplay(metalView.bounds)
    }
}

/// 图像根视图：把外观切换转给控制器，用于重算跟随主题的画布。
private final class CanvasRootView: NSView {
    var onAppearanceChange: (() -> Void)?
    var onContextMenu: ((NSEvent) -> NSMenu?)?
    var onMouseMoved: (() -> Void)?
    private var mouseTrackingArea: NSTrackingArea?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let mouseTrackingArea {
            removeTrackingArea(mouseTrackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        mouseTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        onMouseMoved?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onContextMenu?(event)
    }
}

/// SDR→HDR 推理期间的悬浮提示：玻璃胶囊 + 不确定进度环，
/// 不依赖右侧 inspector 是否可见，禅模式 / 全屏下也能看到。
private final class SDRToHDRProgressView: NSView {
    private let spinner = NSProgressIndicator()
    private let label = NSTextField(
        labelWithString: L10n.t("正在生成 AI HDR…", "Generating AI HDR…")
    )
    private var isProcessing = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isHidden = true

        let glass = GlassSurfaceView(
            cornerRadius: 11,
            tint: Theme.panelGlassTint,
            fallbackMaterial: .popover
        )
        addSubview(glass)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isIndeterminate = true
        spinner.isDisplayedWhenStopped = false

        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .labelColor
        label.setAccessibilityLabel(label.stringValue)

        let stack = NSStackView(views: [spinner, label])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),

            stack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    func setProcessing(_ processing: Bool) {
        guard isProcessing != processing else { return }
        isProcessing = processing
        isHidden = !processing
        if processing {
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
        }
    }
}
