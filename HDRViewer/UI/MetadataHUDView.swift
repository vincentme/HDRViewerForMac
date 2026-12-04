import AppKit

final class MetadataHUDView: NSView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")

    private var metadata: ImageMetadata?
    private var displayHeadroom: Float = 1.0
    private var potentialHeadroom: Float = 1.0
    private var displayBrightness: Float?
    private var showsDebugInfo = false
    private var playbackFrame: Int?
    /// SDR→HDR 生成后的显示 headroom；nil 时使用原始 metadata。
    private var contentHeadroomOverride: Float?
    private var sdrToHDRDebugInfo: String?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.62).cgColor
        layer?.cornerRadius = 8
        layer?.masksToBounds = true

        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.lineBreakMode = .byTruncatingMiddle

        detailLabel.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
        detailLabel.textColor = NSColor.white.withAlphaComponent(0.82)
        detailLabel.maximumNumberOfLines = 0

        let stack = NSStackView(views: [titleLabel, detailLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10)
        ])
    }

    required init?(coder: NSCoder) {
        nil
    }

    func update(fileName: String, metadata: ImageMetadata) {
        self.metadata = metadata
        titleLabel.stringValue = fileName
        rebuildDetails()
    }

    func setDisplayHeadroom(_ current: Float, potential: Float, brightness: Float?) {
        displayHeadroom = current
        potentialHeadroom = potential
        displayBrightness = brightness
        rebuildDetails()
    }

    func setContentHeadroomOverride(_ headroom: Float?) {
        contentHeadroomOverride = headroom
        rebuildDetails()
    }

    func setSDRToHDRDebugInfo(_ info: String?) {
        sdrToHDRDebugInfo = info
        rebuildDetails()
    }

    func setDebugInfoVisible(_ visible: Bool) {
        showsDebugInfo = visible
        rebuildDetails()
    }

    /// 动画当前帧（从 0 开始）；单帧传 nil。
    func setPlaybackFrame(_ index: Int?) {
        guard playbackFrame != index else { return }
        playbackFrame = index
        rebuildDetails()
    }

    private func rebuildDetails() {
        guard let metadata else {
            detailLabel.stringValue = ""
            return
        }

        let displayedContentHeadroom = contentHeadroomOverride ?? metadata.contentHeadroom
        let content = String(format: "%.2f×", displayedContentHeadroom)
        let current = String(format: "%.2f×", displayHeadroom)
        let potential = String(format: "%.2f×", potentialHeadroom)
        let brightness = displayBrightness.map {
            "\(Int(($0 * 100).rounded()))%"
        } ?? "—"
        let compression = displayedContentHeadroom > displayHeadroom + 0.01
            ? (L10n.t(" · HDR 高光已压缩", " · HDR highlights compressed"))
            : ""
        let alpha = metadata.hasAlpha ? "Alpha" : L10n.t("无 Alpha", "No Alpha")

        let frameLine: String
        if let animation = metadata.animation {
            let position = playbackFrame.map { L10n.framePosition(index: $0 + 1, count: animation.count) } ?? ""
            frameLine = "\(position)\(animation.summary)  ·  \(alpha)  ·  \(metadata.orientationName)"
        } else {
            frameLine = "\(L10n.t("1 帧", "1 frame"))  ·  \(alpha)  ·  \(metadata.orientationName)"
        }

        var text = """
        \(metadata.width) × \(metadata.height)  ·  \(metadata.bitDepthDescription)  ·  \(metadata.colorSpaceDisplayName)
        \(L10n.t("内容 headroom", "Content headroom")) \(content)  ·  \(L10n.t("显示 headroom", "Display headroom")) \(current) / \(L10n.t("潜在", "Potential")) \(potential)  ·  \(L10n.t("屏幕亮度档位", "Brightness level")) \(brightness)\(compression)
        \(frameLine)
        """

        if showsDebugInfo {
            if let sdrToHDRDebugInfo {
                text += "\n" + sdrToHDRDebugInfo
            }
            text += "\n" + Self.debugDescription(metadata)
        }

        detailLabel.stringValue = text
    }

    /// headroom 调试面板：增益图参数与融合来源。
    private static func debugDescription(_ metadata: ImageMetadata) -> String {
        guard let summary = metadata.gainMap else {
            return L10n.t("gain map  无", "Gain map: none")
        }

        let gain = summary.metadata
        return """
        \(L10n.t("gain map  \(summary.source)", "Gain map: \(summary.source)"))
        base \(String(format: "%+.2f", gain.baseHeadroom)) EV  ·  alt \(String(format: "%+.2f", gain.alternateHeadroom)) EV → \(String(format: "%.2f×", gain.alternateHeadroomLinear))
        gain \(String(format: "%+.2f", gain.gainMapMin)) ~ \(String(format: "%+.2f", gain.gainMapMax)) EV  ·  γ \(String(format: "%.2f", gain.gamma))
        offset \(String(format: "%.4f", gain.baseOffset)) / \(String(format: "%.4f", gain.alternateOffset))
        """
    }
}
