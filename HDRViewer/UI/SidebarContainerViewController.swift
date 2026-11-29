import AppKit

/// 左栏容器：上半目录树、下半元数据面板，中间一条分隔线。
///
/// 面板固定高度，窗口变高时只让目录树变长；这样信息面板的可读高度不会随窗口
/// 抖动，也避免用 `NSSplitViewController` 时初始厚度只能取到最小值的限制。
final class SidebarContainerViewController: NSViewController {
    /// 元数据面板的固定高度。
    static let metadataHeight: CGFloat = 236

    private let treeViewController: BrowserViewController
    private let metadataPanel: MetadataPanelViewController

    init(treeViewController: BrowserViewController, metadataPanel: MetadataPanelViewController) {
        self.treeViewController = treeViewController
        self.metadataPanel = metadataPanel
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    override func loadView() {
        view = NSView()

        addChild(treeViewController)
        addChild(metadataPanel)

        let treeView = treeViewController.view
        treeView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(treeView)

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(separator)

        let metadataView = metadataPanel.view
        metadataView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(metadataView)

        NSLayoutConstraint.activate([
            treeView.topAnchor.constraint(equalTo: view.topAnchor),
            treeView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            treeView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            treeView.bottomAnchor.constraint(equalTo: separator.topAnchor),

            separator.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),

            metadataView.topAnchor.constraint(equalTo: separator.bottomAnchor),
            metadataView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            metadataView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            metadataView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            metadataView.heightAnchor.constraint(equalToConstant: Self.metadataHeight)
        ])
    }
}
