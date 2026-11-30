import AppKit

final class MainWindowController: NSWindowController {
    let mainViewController = MainViewController()
    let recentMenu = NSMenu()
    private var keyMonitor: Any?

    /// 胶片条开关按钮；状态变化时换图标与提示文字。
    weak var filmstripToolbarItem: NSToolbarItem?
    /// 视图模式切换按钮；单按钮比两段控件省空间，窄窗口下先于缩放簇保留。
    weak var viewModeToolbarItem: NSToolbarItem?

    /// 缩放簇（单胶囊五段）：适应 / 1:1 / 填充 为持久选中段，
    /// −/+ 为自由缩放动作（点击后立即恢复当前模式段的高亮）。
    /// macOS 26 工具栏相邻项各自渲染成圆胶囊，真分组只能靠分段控件。
    lazy var zoomClusterControl: NSSegmentedControl = {
        let control = NSSegmentedControl(
            labels: [
                L10n.t("适应", "Fit"),
                L10n.t("1:1", "1:1"),
                L10n.t("填充", "Fill"),
                "",  // −
                ""   // +
            ],
            trackingMode: .selectOne,
            target: self,
            action: #selector(zoomClusterChanged(_:))
        )
        control.selectedSegment = ViewPreferences.zoomMode.rawValue
        control.font = .systemFont(ofSize: 11)
        control.setImage(
            NSImage(systemSymbolName: "minus.magnifyingglass", accessibilityDescription: L10n.t("缩小", "Zoom Out")),
            forSegment: 3
        )
        control.setImage(
            NSImage(systemSymbolName: "plus.magnifyingglass", accessibilityDescription: L10n.t("放大", "Zoom In")),
            forSegment: 4
        )
        control.setWidth(24, forSegment: 3)
        control.setWidth(24, forSegment: 4)
        return control
    }()

    /// 打开簇（单胶囊两段）：📁 打开文件夹动作，🕐 点击手动弹出最近菜单。
    /// `.momentary` 下 setMenu 的自动弹出不可靠，改为 action 里 popUp。
    lazy var openClusterControl: NSSegmentedControl = {
        let control = NSSegmentedControl(
            images: [
                NSImage(systemSymbolName: "folder", accessibilityDescription: L10n.t("打开文件夹", "Open Folder"))!,
                NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: L10n.t("最近", "Recent"))!
            ],
            trackingMode: .momentary,
            target: self,
            action: #selector(openClusterChanged(_:))
        )
        control.setWidth(30, forSegment: 0)
        control.setWidth(30, forSegment: 1)
        return control
    }()

    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1320, height: 860),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "HDR Viewer"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.backgroundColor = .windowBackgroundColor
        window.minSize = NSSize(width: 1040, height: 700)
        window.isReleasedWhenClosed = false

        self.init(window: window)
        // 工具栏状态同步：缩放模式 / 胶片条可见性变化（菜单、快捷键、禅模式、
        // 目录切换都汇聚到这两条路径）实时反映到工具栏控件上。
        mainViewController.onZoomModeChange = { [weak self] mode in
            self?.zoomClusterControl.selectedSegment = mode.rawValue
        }
        mainViewController.onViewModeChange = { [weak self] _ in
            guard let self else { return }
            self.updateViewModeToolbarItem()
            // 网格里没有单张缩放/平移，缩放簇置灰避免误以为可用。
            self.zoomClusterControl.isEnabled = self.mainViewController.viewMode == .loupe
        }
        mainViewController.onFilmstripStateChange = { [weak self] in
            self?.updateFilmstripToggleItem()
        }
        installKeyMonitorIfNeeded()
        window.contentViewController = mainViewController
        window.appearance = AppearancePreferences.mode.appearance
        window.toolbar = makeToolbar()

        // 设置 contentViewController 会把窗口收缩到最小尺寸，尺寸恢复必须放在其后。
        window.setContentSize(NSSize(width: 1320, height: 860))
        window.center()
        window.setFrameUsingName("HDRViewer.MainWindow")
        window.setFrameAutosaveName("HDRViewer.MainWindow")
    }

    override func windowDidLoad() {
        super.windowDidLoad()
        window?.makeKeyAndOrderFront(nil)
        installKeyMonitorIfNeeded()
    }

    deinit {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
    }

    /// 纯字母快捷键不能用菜单 keyEquivalent（会和搜索框输入冲突），
    /// 用本地事件监听，并在文本输入获得焦点时放行：F 禅模式、G 网格、E 单张。
    private func installKeyMonitorIfNeeded() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }

            // zen 收起目录栏后，方向键 / Return 需要绕过失效的第一响应者链。
            if self.handleZenArrow(event) { return nil }
            if self.handleZenReturn(event) { return nil }

            guard let key = event.charactersIgnoringModifiers?.lowercased(),
                  key == "f" || key == "g" || key == "e"
            else { return event }

            let blocked: NSEvent.ModifierFlags = [.command, .control, .option]
            guard event.modifierFlags.intersection(blocked).isEmpty else { return event }

            let responder = self.window?.firstResponder
            guard !(responder is NSText || responder is NSTextField) else { return event }

            // 长按只触发一次。
            if event.isARepeat { return nil }

            switch key {
            case "f":
                self.toggleZenMode(nil)
            case "g":
                self.mainViewController.setViewMode(.grid)
            case "e":
                self.mainViewController.setViewMode(.loupe)
            default:
                return event
            }
            return nil
        }
    }

    /// zen 模式会折叠目录栏，第一响应者可能落到窗口上；方向键仍应导航。
    private func handleZenArrow(_ event: NSEvent) -> Bool {
        let isArrow = event.keyCode == KeyCode.leftArrow
            || event.keyCode == KeyCode.rightArrow
            || event.keyCode == KeyCode.upArrow
            || event.keyCode == KeyCode.downArrow
        let blocked: NSEvent.ModifierFlags = [.command, .control, .option]
        guard mainViewController.isZenMode,
              isArrow,
              event.modifierFlags.intersection(blocked).isEmpty,
              event.windowNumber == window?.windowNumber,
              window?.attachedSheet == nil,
              mainViewController.hasNavigableImages
        else { return false }

        let responder = window?.firstResponder
        guard !(responder is NSText || responder is NSTextField) else { return false }

        if mainViewController.viewMode == .grid {
            let direction: GridDirection
            switch event.keyCode {
            case KeyCode.leftArrow: direction = .left
            case KeyCode.rightArrow: direction = .right
            case KeyCode.upArrow: direction = .up
            default: direction = .down
            }
            mainViewController.moveGridSelection(direction)
        } else {
            // 单张模式只有左右键切图；上下键留给其他响应者。
            guard event.keyCode == KeyCode.leftArrow || event.keyCode == KeyCode.rightArrow else {
                return false
            }
            if event.keyCode == KeyCode.leftArrow {
                mainViewController.selectPreviousImage()
            } else {
                mainViewController.selectNextImage()
            }
        }
        return true
    }

    /// zen 下 Return 同样在网格 / 单张之间循环。
    private func handleZenReturn(_ event: NSEvent) -> Bool {
        let blocked: NSEvent.ModifierFlags = [.command, .control, .option]
        guard mainViewController.isZenMode,
              KeyCode.isReturn(event.keyCode),
              event.modifierFlags.intersection(blocked).isEmpty,
              event.windowNumber == window?.windowNumber,
              window?.attachedSheet == nil
        else { return false }

        let responder = window?.firstResponder
        guard !(responder is NSText || responder is NSTextField) else { return false }

        mainViewController.toggleViewMode()
        return true
    }

    @objc func openFolder(_ sender: Any?) {
        mainViewController.openFolder(sender)
    }

    func openFolder(at url: URL) {
        mainViewController.openFolder(at: url)
    }

    @objc func setDecodeDimension(_ sender: NSMenuItem) {
        let value = (sender.representedObject as? NSNumber)?.intValue ?? 0
        mainViewController.setDecodeDimension(value)
    }

    @objc func setAppearance(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? Int,
              let mode = AppearancePreferences.Mode(rawValue: raw)
        else { return }
        setAppearanceMode(mode)
    }

    /// 菜单动作持久化；`--ui-script` 的 appearance 步骤传 persist: false。
    func setAppearanceMode(_ mode: AppearancePreferences.Mode, persist: Bool = true) {
        if persist { AppearancePreferences.mode = mode }
        AppearancePreferences.apply()
        window?.appearance = mode.appearance
        window?.backgroundColor = .windowBackgroundColor
    }

    @objc func togglePlayback(_ sender: Any?) {
        mainViewController.togglePlayback(sender)
    }

    @objc func previousFrame(_ sender: Any?) {
        mainViewController.previousFrame(sender)
    }

    @objc func nextFrame(_ sender: Any?) {
        mainViewController.nextFrame(sender)
    }

    func toggleFilmstrip() {
        mainViewController.toggleFilmstrip()
    }

    @objc func refresh(_ sender: Any?) {
        mainViewController.refresh()
    }

    @objc func previousImage(_ sender: Any?) {
        mainViewController.selectPreviousImage()
    }

    @objc func nextImage(_ sender: Any?) {
        mainViewController.selectNextImage()
    }

    @objc func toggleMetadata(_ sender: Any?) {
        mainViewController.toggleMetadata()
    }

    @objc func toggleZenMode(_ sender: Any?) {
        mainViewController.toggleZenMode()
    }

    @objc func toggleSidebar(_ sender: Any?) {
        mainViewController.toggleSidebar()
    }

    @objc func setZoomMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? Int,
              let mode = ViewPreferences.ZoomMode(rawValue: raw) else { return }
        mainViewController.setZoomMode(mode)
    }

    @objc func setViewMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? Int,
              let mode = ViewPreferences.ViewMode(rawValue: raw) else { return }
        mainViewController.setViewMode(mode)
    }

    @objc func zoomInAction(_ sender: Any?) {
        mainViewController.zoomIn()
    }

    @objc func zoomOutAction(_ sender: Any?) {
        mainViewController.zoomOut()
    }

    @objc func setBackground(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? Int,
              let style = ViewPreferences.Background(rawValue: raw) else { return }
        if style == .custom {
            let panel = NSColorPanel.shared
            panel.setAction(#selector(customColorChanged(_:)))
            panel.setTarget(self)
            panel.color = ViewPreferences.customColor
            panel.isContinuous = true
            panel.orderFrontRegardless()
        }
        mainViewController.setBackground(style)
    }

    @objc private func customColorChanged(_ panel: NSColorPanel) {
        ViewPreferences.customColor = panel.color
        mainViewController.setBackground(.custom)
    }

    @objc func setThumbnailSize(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? Int,
              let size = ViewPreferences.ThumbnailSize(rawValue: raw) else { return }
        mainViewController.setThumbnailSize(size)
    }

    @objc func toggleMetadataCollapse(_ sender: Any?) {
        mainViewController.toggleMetadataCollapse()
    }

    @objc func toggleFilmstripVisibility(_ sender: Any?) {
        mainViewController.toggleFilmstripVisibility()
        updateFilmstripToggleItem()
    }

    @objc func toggleViewMode(_ sender: Any?) {
        mainViewController.setViewMode(mainViewController.viewMode == .grid ? .loupe : .grid)
    }

    @objc func zoomClusterChanged(_ sender: Any?) {
        // 直接点击时 sender 是分段控件；经溢出菜单转发时是 NSMenuItem——
        // 已为簇设置 menuFormRepresentation（缩放适配子菜单），防御性忽略。
        guard let control = sender as? NSSegmentedControl else { return }
        switch control.selectedSegment {
        case 0: mainViewController.setZoomMode(.fit)
        case 1: mainViewController.setZoomMode(.actual)
        case 2: mainViewController.setZoomMode(.fill)
        case 3: mainViewController.zoomOut()
        case 4: mainViewController.zoomIn()
        default: break
        }
        // −/+ 是动作段：点击后恢复当前模式段的高亮，不让动作段停留选中态。
        if control.selectedSegment >= 3 {
            control.selectedSegment = ViewPreferences.zoomMode.rawValue
        }
    }

    @objc func openClusterChanged(_ sender: Any?) {
        // 直接点击时 sender 是分段控件；经溢出菜单转发时是 NSMenuItem——
        // 已为簇设置 menuFormRepresentation（打开文件夹…），防御性忽略。
        guard let control = sender as? NSSegmentedControl else { return }
        switch control.selectedSegment {
        case 0:
            mainViewController.openFolder(nil)
        case 1:
            presentRecentMenu(from: control, segment: 1)
        default: break
        }
    }

    /// 在「最近」段弹出最近菜单。macOS 26 工具栏对自定义视图不重新挂载窗口
    /// （`view.window` 恒为 nil，popUp(in: view) 无法定位），改用点击时的全局
    /// 鼠标位置锚定——真实点击时菜单正好出现在光标下方。
    func presentRecentMenu(from control: NSSegmentedControl, segment: Int) {
        mainViewController.rebuildRecentMenu(into: recentMenu)
        let mouse = NSEvent.mouseLocation  // 屏幕坐标（左下原点）
        recentMenu.popUp(positioning: nil, at: NSPoint(x: mouse.x + 4, y: mouse.y - 4), in: nil)
    }

    /// 单按钮显示「下一步动作」：单张时显示网格图标，网格时显示单张图标。
    func updateViewModeToolbarItem() {
        guard let item = viewModeToolbarItem else { return }
        let isGrid = mainViewController.viewMode == .grid
        let symbol = isGrid ? "photo" : "square.grid.2x2"
        let title = isGrid
            ? L10n.t("单张视图（E）", "Loupe View (E)")
            : L10n.t("网格视图（G）", "Grid View (G)")
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        item.toolTip = title
    }

    /// 按胶片条当前状态换图标与提示；目录没有直接图片时整条禁用。
    ///
    /// 隐藏态用 `photo.on.rectangle`：`rectangle.bottomthird.inset`（非 filled）
    /// 在运行时取不到（返回 nil，按钮会变空白），实测只有 filled 变体存在。
    func updateFilmstripToggleItem() {
        guard let item = filmstripToolbarItem else { return }
        let hidden = mainViewController.isFilmstripHidden
        item.image = NSImage(
            systemSymbolName: hidden ? "photo.on.rectangle" : "rectangle.bottomthird.inset.filled",
            accessibilityDescription: nil
        )
        item.toolTip = hidden
            ? L10n.t("显示胶片条", "Show Filmstrip")
            : L10n.t("隐藏胶片条", "Hide Filmstrip")
        item.isEnabled = mainViewController.isFilmstripAvailable
    }

    @objc func clearThumbnailCache(_ sender: Any?) {
        mainViewController.clearThumbnailCache()
    }

    @objc func toggleDebugInfo(_ sender: Any?) {
        mainViewController.toggleDebugInfo()
    }

    @objc func toggleSelfFusion(_ sender: Any?) {
        mainViewController.toggleSelfFusion()
    }

    @objc func setMemoryCacheLimit(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? NSNumber else { return }
        mainViewController.setMemoryCacheLimit(bytes: value.intValue)
    }
}
