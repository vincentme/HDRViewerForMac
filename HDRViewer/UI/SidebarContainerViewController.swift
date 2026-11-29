import AppKit

/// 左栏容器：上半目录树、下半信息面板，中间是可拖动的分隔线。
///
/// 信息面板有三种独立状态：拖动高度 storedHeight、折叠 isMetadataCollapsed、
/// 隐藏 isMetadataHidden。当前高度由这三者推导，避免互相覆盖。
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

    /// 用户拖动的展开高度；折叠/隐藏都不修改它。
    private var storedHeight: CGFloat = defaultMetadataHeight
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
        if let saved = defaults.object(forKey: Self.heightKey) as? Double {
            storedHeight = CGFloat(saved)
        }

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
            equalToConstant: effectiveHeight()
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

    /// 当前高度完全由三个独立状态推导。
    private func effectiveHeight() -> CGFloat {
        if isMetadataHidden { return 0 }
        if isMetadataCollapsed { return Self.collapsedHeight }
        return storedHeight
    }

    private func applyHeight(animated: Bool) {
        metadataHeightConstraint.constant = effectiveHeight()
        metadataPanel.view.isHidden = isMetadataHidden
        divider.isHidden = isMetadataHidden
        guard animated else {
            view.layoutSubtreeIfNeeded()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.allowsImplicitAnimation = true
            view.layoutSubtreeIfNeeded()
        }
    }

    private func dragMetadata(by delta: CGFloat) {
        guard !isMetadataHidden, !isMetadataCollapsed else { return }
        let maxHeight = view.bounds.height - Self.minTreeHeight
        guard maxHeight > Self.minMetadataHeight else { return }
        let target = min(max(storedHeight + delta, Self.minMetadataHeight), maxHeight)
        guard abs(target - storedHeight) > 0.5 else { return }
        storedHeight = target
        metadataHeightConstraint.constant = target
        UserDefaults.standard.set(Double(target), forKey: Self.heightKey)
    }

    #if DEBUG
    func debugDragMetadata(by delta: CGFloat) { dragMetadata(by: delta) }

    /// 模拟真实鼠标：在 divider 中心按下、拖动 delta、抬起。
    func debugRealDrag(by delta: CGFloat) {
        guard let window = view.window else { return }
        let center = view.convert(NSPoint(x: divider.frame.midX, y: divider.frame.midY), to: nil)
        let endY = center.y + delta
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
        applyHeight(animated: true)
    }

    func setMetadataHidden(_ hidden: Bool) {
        guard isMetadataHidden != hidden else { return }
        isMetadataHidden = hidden
        UserDefaults.standard.set(hidden, forKey: Self.hiddenKey)
        applyHeight(animated: true)
    }

    /// 显示面板时若处于折叠态，自动展开（用于菜单「显示信息面板」）。
    func revealMetadata() {
        if isMetadataHidden { isMetadataHidden = false; UserDefaults.standard.set(false, forKey: Self.hiddenKey) }
        if isMetadataCollapsed {
            isMetadataCollapsed = false
            metadataPanel.setCollapsed(false)
            UserDefaults.standard.set(false, forKey: Self.collapsedKey)
        }
        applyHeight(animated: true)
    }
}
