import AppKit

final class ImageCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("ImageCell")

    private let thumbnailView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private(set) var representedURL: URL?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.identifier

        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        thumbnailView.imageScaling = .scaleProportionallyUpOrDown
        thumbnailView.wantsLayer = true
        thumbnailView.layer?.cornerRadius = 3
        thumbnailView.layer?.masksToBounds = true
        thumbnailView.image = Self.placeholderImage
        addSubview(thumbnailView)
        imageView = thumbnailView

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 12)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        addSubview(titleLabel)
        textField = titleLabel

        NSLayoutConstraint.activate([
            thumbnailView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            thumbnailView.centerYAnchor.constraint(equalTo: centerYAnchor),
            thumbnailView.widthAnchor.constraint(equalToConstant: 52),
            thumbnailView.heightAnchor.constraint(equalToConstant: 38),

            titleLabel.leadingAnchor.constraint(equalTo: thumbnailView.trailingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        nil
    }

    func configure(with item: ImageItem) {
        representedURL = item.url
        titleLabel.stringValue = item.displayPath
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
