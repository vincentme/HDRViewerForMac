import AppKit

/// 左栏容器：上半目录树、下半信息面板，中间是可拖动的分隔线。
///
/// 信息面板高度可拖、可隐藏；高度与隐藏状态写入 UserDefaults，下次启动恢复。
/// 不用 `NSSplitViewController`：实测它的 `setPosition` 在 Auto Layout 下无效、
/// 折叠状态也不可控，直接用约束改高度更简单。
final class SidebarContainerViewController: NSViewController {
    static let defaultMetadataHeight: CGFloat = 300
    static let collapsedHeight: CGFloat = 28
    private static let minMetadataHeight: CGFloat = 120
    private static let minTreeHeight: CGFloat = 140
    private static let heightKey = "HDRViewer.MetadataHeight"
    private static let hiddenKey = "HDRViewer.MetadataHidden"
    private static let collapsedKey = "HDRViewer.MetadataCollapsed"

    private let treeViewController: BrowserViewController
    private let metadataPanel: MetadataPanelViewController

    private var divider: PaneDividerView!
    private var metadataHeightConstraint: NSLayoutConstraint!
    private var heightBeforeHide: CGFloat = defaultMetadataHeight

    private(set) var isMetadataHidden = false
    private(set) var isMetadataCollapsed = false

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
        isMetadataCollapsed = defaults.bool(forKey: Self.collapsedKey)
        let storedHeight = defaults.object(forKey: Self.heightKey) as? Double
        let initialHeight = CGFloat(storedHeight ?? Double(Self.defaultMetadataHeight))
        heightBeforeHide = initialHeight

        addChild(treeViewController)
        addChild(metadataPanel)

        let treeView = treeViewController.view
        treeView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(treeView)

        let metadataView = metadataPanel.view
        metadataView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(metadataView)

        // divider 最后添加，保证 z-order 高于两个面板，命中区不被盖住
        divider = PaneDividerView()
        divider.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(divider)

        metadataHeightConstraint = metadataView.heightAnchor.constraint(
            equalToConstant: isMetadataHidden ? 0 : (isMetadataCollapsed ? Self.collapsedHeight : initialHeight)
        )

        NSLayoutConstraint.activate([
            treeView.topAnchor.constraint(equalTo: view.topAnchor),
            treeView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            treeView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            treeView.bottomAnchor.constraint(equalTo: metadataView.topAnchor),

            divider.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: PaneDividerView.thickness),
            divider.centerYAnchor.constraint(equalTo: metadataView.topAnchor),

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
        metadataPanel.setCollapsed(isMetadataCollapsed)
        metadataPanel.onToggleCollapse = { [weak self] in
            self?.toggleMetadataCollapse()
        }
    }

    private func dragMetadata(by delta: CGFloat) {
        guard !isMetadataHidden, !isMetadataCollapsed else { return }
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

    /// 模拟真实鼠标：在 divider 中心按下、拖动 delta、抬起。
    func debugRealDrag(by delta: CGFloat, steps: Int = 1) {
        guard let window = view.window else { return }
        let center = view.convert(NSPoint(x: divider.frame.midX, y: divider.frame.midY), to: nil)
        let startY = center.y
        let endY = startY + delta
        _ = steps
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: center,
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1),
              let drag = NSEvent.mouseEvent(with: .leftMouseDragged,
                location: NSPoint(x: center.x, y: endY), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime + 0.05,
                windowNumber: window.windowNumber, context: nil,
                eventNumber: 2, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp,
                location: NSPoint(x: center.x, y: endY), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime + 0.1,
                windowNumber: window.windowNumber, context: nil,
                eventNumber: 3, clickCount: 1, pressure: 0)
        else { return }
        NSApp.postEvent(up, atStart: true)
        NSApp.postEvent(drag, atStart: true)
        window.sendEvent(down)
    }
    #endif

    func toggleMetadataCollapse() {
        guard !isMetadataHidden else { return }
        isMetadataCollapsed.toggle()
        metadataPanel.setCollapsed(isMetadataCollapsed)
        UserDefaults.standard.set(isMetadataCollapsed, forKey: Self.collapsedKey)
        if isMetadataCollapsed {
            heightBeforeHide = metadataHeightConstraint.constant
            metadataHeightConstraint.constant = Self.collapsedHeight
        } else {
            metadataHeightConstraint.constant = heightBeforeHide
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.allowsImplicitAnimation = true
            view.layoutSubtreeIfNeeded()
        }
    }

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
