import AppKit

/// 图像区下方的胶片条。
///
/// 第 1 期只占位，确认高度与折叠行为；第 2 期接入当前目录的缩略图、
/// 选中同步与「每个目录记住上次那张」。
final class FilmstripViewController: NSViewController {
    var onToggleCollapse: (() -> Void)?

    private let backgroundView = NSVisualEffectView()
    private let titleLabel = NSTextField(labelWithString: "胶片条")
    private let hintLabel = NSTextField(labelWithString: "当前目录的图片会显示在这里")
    private let collapseButton = NSButton()

    override func loadView() {
        view = NSView()

        backgroundView.material = .contentBackground
        backgroundView.blendingMode = .withinWindow
        backgroundView.state = .followsWindowActiveState
        backgroundView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(backgroundView)

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(separator)

        titleLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(titleLabel)

        hintLabel.font = .systemFont(ofSize: 11.5)
        hintLabel.textColor = .tertiaryLabelColor
        hintLabel.alignment = .center
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hintLabel)

        collapseButton.isBordered = false
        collapseButton.bezelStyle = .inline
        collapseButton.imagePosition = .imageOnly
        collapseButton.contentTintColor = .secondaryLabelColor
        collapseButton.target = self
        collapseButton.action = #selector(toggleCollapse(_:))
        collapseButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collapseButton)
        updateCollapseButton(collapsed: false)

        NSLayoutConstraint.activate([
            backgroundView.topAnchor.constraint(equalTo: view.topAnchor),
            backgroundView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backgroundView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            backgroundView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            separator.topAnchor.constraint(equalTo: view.topAnchor),
            separator.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),

            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            titleLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),

            collapseButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            collapseButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            collapseButton.widthAnchor.constraint(equalToConstant: 18),
            collapseButton.heightAnchor.constraint(equalToConstant: 18),

            hintLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            hintLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 12),
            hintLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
            hintLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16)
        ])
    }

    /// 折叠时只保留标题栏，缩略图区域让给预览。
    func setCollapsed(_ collapsed: Bool) {
        hintLabel.isHidden = collapsed
        updateCollapseButton(collapsed: collapsed)
    }

    private func updateCollapseButton(collapsed: Bool) {
        let name = collapsed ? "chevron.up" : "chevron.down"
        collapseButton.image = NSImage(
            systemSymbolName: name,
            accessibilityDescription: collapsed ? "展开胶片条" : "收起胶片条"
        )
        collapseButton.toolTip = collapsed ? "展开胶片条" : "收起胶片条"
    }

    @objc private func toggleCollapse(_ sender: Any?) {
        onToggleCollapse?()
    }
}
