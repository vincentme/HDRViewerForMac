import AppKit

/// 幻灯片播放中的悬浮控制条：上一张 / 暂停 / 下一张 / 进度 / 停止。
final class SlideshowBarView: NSView {
    var onPrevious: (() -> Void)?
    var onTogglePause: (() -> Void)?
    var onNext: (() -> Void)?
    var onStop: (() -> Void)?

    private let previousButton = NSButton()
    private let pauseButton = NSButton()
    private let nextButton = NSButton()
    private let stopButton = NSButton()
    private let counterLabel = NSTextField(labelWithString: "")
    private var isPaused = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        let glass = GlassSurfaceView(
            cornerRadius: 12,
            tint: Theme.panelGlassTint,
            fallbackMaterial: .popover
        )
        addSubview(glass)

        configure(previousButton, symbol: "backward.fill", label: L10n.t("上一张", "Previous"), action: #selector(previousClicked))
        configure(pauseButton, symbol: "pause.fill", label: L10n.t("播放/暂停", "Play/Pause"), action: #selector(pauseClicked))
        configure(nextButton, symbol: "forward.fill", label: L10n.t("下一张", "Next"), action: #selector(nextClicked))
        configure(stopButton, symbol: "stop.fill", label: L10n.t("停止幻灯片", "Stop Slideshow"), action: #selector(stopClicked))

        counterLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        counterLabel.textColor = .secondaryLabelColor
        counterLabel.alignment = .center
        counterLabel.widthAnchor.constraint(equalToConstant: 58).isActive = true

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.widthAnchor.constraint(equalToConstant: 1).isActive = true
        separator.heightAnchor.constraint(equalToConstant: 16).isActive = true

        let stack = NSStackView(views: [
            previousButton, pauseButton, nextButton,
            counterLabel, separator, stopButton
        ])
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

            stack.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12)
        ])
    }

    required init?(coder: NSCoder) {
        nil
    }

    func update(index: Int, count: Int, isPaused: Bool) {
        self.isPaused = isPaused
        counterLabel.stringValue = "\(index) / \(count)"
        let symbol = isPaused ? "play.fill" : "pause.fill"
        pauseButton.image = NSImage(
            systemSymbolName: symbol,
            accessibilityDescription: L10n.t("播放/暂停", "Play/Pause")
        )
    }

    private func configure(_ button: NSButton, symbol: String, label: String, action: Selector) {
        button.bezelStyle = .regularSquare
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.contentTintColor = .labelColor
        button.toolTip = label
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 18).isActive = true
        button.heightAnchor.constraint(equalToConstant: 18).isActive = true
    }

    @objc private func previousClicked() {
        onPrevious?()
    }

    @objc private func pauseClicked() {
        onTogglePause?()
    }

    @objc private func nextClicked() {
        onNext?()
    }

    @objc private func stopClicked() {
        onStop?()
    }
}
