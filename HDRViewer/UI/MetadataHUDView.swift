import AppKit

final class MetadataHUDView: NSView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")

    private var metadata: ImageMetadata?
    private var displayHeadroom: Float = 1.0
    private var potentialHeadroom: Float = 1.0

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

    func setDisplayHeadroom(_ current: Float, potential: Float) {
        displayHeadroom = current
        potentialHeadroom = potential
        rebuildDetails()
    }

    private func rebuildDetails() {
        guard let metadata else {
            detailLabel.stringValue = ""
            return
        }

        let content = String(format: "%.2f×", metadata.contentHeadroom)
        let current = String(format: "%.2f×", displayHeadroom)
        let potential = String(format: "%.2f×", potentialHeadroom)
        let alpha = metadata.hasAlpha ? "Alpha" : "无 Alpha"

        detailLabel.stringValue = """
        \(metadata.width) × \(metadata.height)  ·  \(metadata.bitDepth)-bit  ·  \(metadata.colorSpaceName)
        内容 headroom \(content)  ·  显示 headroom \(current) / 潜在 \(potential)
        \(metadata.frameCount) 帧  ·  \(alpha)  ·  \(metadata.orientationName)
        """
    }
}
