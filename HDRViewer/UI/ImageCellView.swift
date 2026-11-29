import AppKit

/// 侧边栏里的图片行：缩略图 + 文件名 + 格式徽标。
final class ImageCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("ImageCell")

    private let thumbnailView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let badgeLabel = NSTextField(labelWithString: "")
    private(set) var representedURL: URL?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.identifier

        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        thumbnailView.imageScaling = .scaleProportionallyUpOrDown
        thumbnailView.wantsLayer = true
        thumbnailView.layer?.cornerRadius = 4
        thumbnailView.layer?.masksToBounds = true
        thumbnailView.image = Self.placeholderImage
        thumbnailView.contentTintColor = .tertiaryLabelColor
        addSubview(thumbnailView)
        imageView = thumbnailView

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 12.5)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        addSubview(titleLabel)
        textField = titleLabel

        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.font = .monospacedSystemFont(ofSize: 9.5, weight: .medium)
        badgeLabel.textColor = .tertiaryLabelColor
        badgeLabel.alignment = .right
        badgeLabel.setContentHuggingPriority(.required, for: .horizontal)
        badgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(badgeLabel)

        NSLayoutConstraint.activate([
            thumbnailView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            thumbnailView.centerYAnchor.constraint(equalTo: centerYAnchor),
            thumbnailView.widthAnchor.constraint(equalToConstant: 44),
            thumbnailView.heightAnchor.constraint(equalToConstant: 32),

            titleLabel.leadingAnchor.constraint(equalTo: thumbnailView.trailingAnchor, constant: 8),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            badgeLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 6),
            badgeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            badgeLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        nil
    }

    func configure(with item: ImageItem) {
        representedURL = item.url
        titleLabel.stringValue = item.url.lastPathComponent
        badgeLabel.stringValue = item.url.pathExtension.uppercased()
        thumbnailView.image = Self.placeholderImage
    }

    func setThumbnail(_ image: NSImage?, for url: URL) {
        guard representedURL == url else { return }
        thumbnailView.image = image ?? Self.placeholderImage
    }

    private static var placeholderImage: NSImage? {
        NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
    }
}
