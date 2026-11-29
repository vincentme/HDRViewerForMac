import AppKit

/// 左栏容器：上半目录树、下半信息面板，中间是可拖动的分隔线。
///
/// 信息面板高度可拖、可隐藏；高度与隐藏状态写入 UserDefaults，下次启动恢复。
/// 不用 `NSSplitViewController`：实测它的 `setPosition` 在 Auto Layout 下无效、
/// 折叠状态也不可控，直接用约束改高度更简单。
final class SidebarContainerViewController: NSViewController {
    static let defaultMetadataHeight: CGFloat = 300
    private static let minMetadataHeight: CGFloat = 120
    private static let minTreeHeight: CGFloat = 140
    private static let heightKey = "HDRViewer.MetadataHeight"
    private static let hiddenKey = "HDRViewer.MetadataHidden"

    private let treeViewController: BrowserViewController
    private let metadataPanel: MetadataPanelViewController

    private var divider: PaneDividerView!
    private var metadataHeightConstraint: NSLayoutConstraint!
    private var heightBeforeHide: CGFloat = defaultMetadataHeight

    private(set) var isMetadataHidden = false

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

        let defaults = UserDefaults.standard
        isMetadataHidden = defaults.bool(forKey: Self.hiddenKey)
        let storedHeight = defaults.object(forKey: Self.heightKey) as? Double
        let initialHeight = CGFloat(storedHeight ?? Double(Self.defaultMetadataHeight))
        heightBeforeHide = initialHeight

        addChild(treeViewController)
        addChild(metadataPanel)

        let treeView = treeViewController.view
        treeView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(treeView)

        divider = PaneDividerView()
        divider.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(divider)

        let metadataView = metadataPanel.view
        metadataView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(metadataView)

        metadataHeightConstraint = metadataView.heightAnchor.constraint(
            equalToConstant: isMetadataHidden ? 0 : initialHeight
        )

        NSLayoutConstraint.activate([
            treeView.topAnchor.constraint(equalTo: view.topAnchor),
            treeView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            treeView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            treeView.bottomAnchor.constraint(equalTo: divider.topAnchor),

            divider.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),
            divider.topAnchor.constraint(equalTo: metadataView.topAnchor),

            metadataView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            metadataView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            metadataView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            metadataHeightConstraint
        ])

        divider.onDrag = { [weak self] delta in
            self?.dragMetadata(by: delta)
        }

        metadataView.isHidden = isMetadataHidden
        divider.isHidden = isMetadataHidden
    }

    private func dragMetadata(by delta: CGFloat) {
        guard !isMetadataHidden else { return }
        let maxHeight = view.bounds.height - Self.minTreeHeight
        guard maxHeight > Self.minMetadataHeight else { return }
        let target = min(max(metadataHeightConstraint.constant + delta, Self.minMetadataHeight), maxHeight)
        guard abs(target - metadataHeightConstraint.constant) > 0.5 else { return }
        metadataHeightConstraint.constant = target
        heightBeforeHide = target
        UserDefaults.standard.set(Double(target), forKey: Self.heightKey)
    }

    #if DEBUG
    func debugDragMetadata(by delta: CGFloat) { dragMetadata(by: delta) }
    #endif

    func setMetadataHidden(_ hidden: Bool) {
        guard isMetadataHidden != hidden else { return }
        isMetadataHidden = hidden
        metadataPanel.view.isHidden = hidden
        divider.isHidden = hidden
        if hidden {
            heightBeforeHide = metadataHeightConstraint.constant
            metadataHeightConstraint.constant = 0
        } else {
            metadataHeightConstraint.constant = heightBeforeHide
        }
        UserDefaults.standard.set(hidden, forKey: Self.hiddenKey)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.allowsImplicitAnimation = true
            view.layoutSubtreeIfNeeded()
        }
    }
}
