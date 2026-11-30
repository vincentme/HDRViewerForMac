import AppKit

/// 居中的空状态 / 提示文字；网格、胶片条和图像区共用。
final class EmptyStateView: NSView {
    private let label = NSTextField(labelWithString: "")

    init(font: NSFont = .systemFont(ofSize: 13), color: NSColor = .secondaryLabelColor) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        label.font = font
        label.textColor = color
        label.alignment = .center
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    var text: String {
        get { label.stringValue }
        set { label.stringValue = newValue }
    }

    var textColor: NSColor {
        get { label.textColor ?? .secondaryLabelColor }
        set { label.textColor = newValue }
    }
}
