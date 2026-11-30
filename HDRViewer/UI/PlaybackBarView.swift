import AppKit

/// 动画播放条：播放/暂停、进度滑杆、帧计数。单帧图像时整体隐藏。
final class PlaybackBarView: NSView {
    var onToggle: (() -> Void)?
    var onSeek: ((Int) -> Void)?

    private let playButton = NSButton()
    private let slider = NSSlider()
    private let counterLabel = NSTextField(labelWithString: "")
    private var frameCount = 1
    private var isUpdatingFromPlayer = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        // 悬浮在图像上的播放条：跟随主题的玻璃，26 用 Liquid Glass，15 用 popover 毛玻璃。
        let glass = GlassSurfaceView(
            cornerRadius: 11,
            tint: Theme.panelGlassTint,
            fallbackMaterial: .popover
        )
        addSubview(glass)

        playButton.bezelStyle = .regularSquare
        playButton.isBordered = false
        playButton.imagePosition = .imageOnly
        playButton.image = NSImage(systemSymbolName: "pause.fill", accessibilityDescription: L10n.t("播放/暂停", "Play/Pause"))
        playButton.contentTintColor = .labelColor
        playButton.target = self
        playButton.action = #selector(toggleClicked)
        playButton.translatesAutoresizingMaskIntoConstraints = false

        slider.isContinuous = true
        slider.minValue = 0
        slider.maxValue = 1
        slider.target = self
        slider.action = #selector(sliderChanged)
        slider.controlSize = .small
        slider.trackFillColor = Theme.accent
        slider.translatesAutoresizingMaskIntoConstraints = false

        counterLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        counterLabel.textColor = .secondaryLabelColor
        counterLabel.alignment = .right
        counterLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [playButton, slider, counterLabel])
        stack.orientation = .horizontal
        stack.spacing = 10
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
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),

            playButton.widthAnchor.constraint(equalToConstant: 18),
            playButton.heightAnchor.constraint(equalToConstant: 18),
            counterLabel.widthAnchor.constraint(equalToConstant: 92)
        ])
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        slider.trackFillColor = Theme.accent
    }

    /// 由解码结果设置总帧数与每帧时长摘要。
    func configure(frameCount: Int, animation: FrameAnimation) {
        self.frameCount = max(frameCount, 1)
        slider.maxValue = Double(self.frameCount - 1)
        slider.numberOfTickMarks = 0
        update(index: 0, animation: animation, isPlaying: false)
    }

    func update(index: Int, animation: FrameAnimation, isPlaying: Bool) {
        isUpdatingFromPlayer = true
        slider.doubleValue = Double(index)
        isUpdatingFromPlayer = false

        let delay = animation.delay(at: index) * 1000
        counterLabel.stringValue = String(
            format: "%d / %d · %.0f ms",
            index + 1,
            frameCount,
            delay
        )

        let symbol = isPlaying ? "pause.fill" : "play.fill"
        playButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: L10n.t("播放/暂停", "Play/Pause"))
    }

    @objc private func toggleClicked() {
        onToggle?()
    }

    @objc private func sliderChanged() {
        guard !isUpdatingFromPlayer else { return }
        onSeek?(Int(slider.doubleValue.rounded()))
    }
}
