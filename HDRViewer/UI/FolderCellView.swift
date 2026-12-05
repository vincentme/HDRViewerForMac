import AppKit

/// 侧边栏里的文件夹行：图标 + 名称。
///
/// 图片数量不在这里绘制：outline view 会按层级缩进并等量收窄单元格，
/// 深层节点的数字会被挤到可视区外。数量改由 `BrowserViewController`
/// 的叠加层统一绘制在侧栏右缘。
final class FolderCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("FolderCell")

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.identifier

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        iconView.contentTintColor = .secondaryLabelColor
        iconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        addSubview(iconView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .regular)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingMiddle
        addSubview(titleLabel)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 7),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor)
        ])

        // 标题让位给数量，避免长目录名压到数字上。
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    /// 数量文本距侧栏右缘的默认距离。
    static let defaultCountTrailingInset: CGFloat = 10

    required init?(coder: NSCoder) {
        nil
    }

    func configure(with node: BrowserNode) {
        titleLabel.stringValue = node.title
    }
}
