import AppKit

final class MainWindowController: NSWindowController {
    private let mainViewController = MainViewController()
    private let recentMenu = NSMenu()
    private var keyMonitor: Any?

    /// 胶片条开关按钮；状态变化时换图标与提示文字。
    private weak var filmstripToolbarItem: NSToolbarItem?
    /// 视图模式切换按钮；单按钮比两段控件省空间，窄窗口下先于缩放簇保留。
    private weak var viewModeToolbarItem: NSToolbarItem?

    /// 缩放簇（单胶囊五段）：适应 / 1:1 / 填充 为持久选中段，
    /// −/+ 为自由缩放动作（点击后立即恢复当前模式段的高亮）。
    /// macOS 26 工具栏相邻项各自渲染成圆胶囊，真分组只能靠分段控件。
    private lazy var zoomClusterControl: NSSegmentedControl = {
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
    private lazy var openClusterControl: NSSegmentedControl = {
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
            guard let self,
                  let key = event.charactersIgnoringModifiers?.lowercased(),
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

    @objc func openFolder(_ sender: Any?) {
        mainViewController.openFolder(sender)
    }

    func openFolder(at url: URL) {
        mainViewController.openFolder(at: url)
    }

    #if DEBUG
    /// 调试用：指定窗口内容尺寸，便于在不同窗口大小下检查布局。
    func setWindowContentSize(_ size: NSSize) {
        window?.setContentSize(size)
        window?.center()
    }

    /// 调试用：信息面板滚到底部。
    func copyMetadata() {
        mainViewController.debugCopyMetadata()
    }

    func scrollMetadataToBottom() {
        mainViewController.debugScrollMetadataToBottom()
    }

    /// 调试用：按标题选中目录。
    func selectFolder(titled title: String) {
        mainViewController.debugSelectFolder(titled: title)
    }

    /// 调试用：按文件名选中当前目录里的一张图。
    func selectImage(named name: String) {
        mainViewController.debugSelectImage(named: name)
    }

    /// 调试用：模拟点击目录行。
    func clickFolder(titled title: String) {
        mainViewController.debugClickFolder(titled: title)
    }

    /// 调试用：给当前窗口注入一次方向键。
    func sendArrowKey(forward: Bool) {
        guard let window, window.isKeyWindow else { return }
        let keyCode: UInt16 = forward ? KeyCode.rightArrow : KeyCode.leftArrow
        let scalar = forward ? NSRightArrowFunctionKey : NSLeftArrowFunctionKey
        let chars = String(UnicodeScalar(UInt32(scalar))!)
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: chars,
            charactersIgnoringModifiers: chars,
            isARepeat: false,
            keyCode: keyCode
        ) else { return }
        window.sendEvent(event)
    }

    #if DEBUG
    func toggleMetaCollapse() { mainViewController.debugToggleMetadataCollapse() }
    func dragSidebarEdge(by delta: CGFloat) { mainViewController.debugDragSidebarEdge(by: delta) }
    func realDragSidebarEdge(by delta: CGFloat) { mainViewController.debugRealDragSidebarEdge(by: delta) }
    func setFilmstripHidden(_ hidden: Bool) { mainViewController.debugSetFilmstripHidden(hidden) }
    #if DEBUG
    func setZoom(_ raw: Int) { mainViewController.debugSetZoom(raw) }
    /// 调试用：模拟图像区双击（适应 ↔ 1:1 切换）。
    func debugDoubleClickImage() { mainViewController.debugToggleFitActual() }

    /// 调试用：弹出最近菜单验证内容与挂接。
    func debugOpenRecentMenu() { debugOpenRecentMenu(retry: 0) }
    func setBg(_ raw: Int) { mainViewController.debugSetBackground(raw) }
    func setThumb(_ raw: Int) { mainViewController.debugSetThumb(raw) }
    /// 调试用：切换网格 / 单张（不持久化）。
    func debugSetViewMode(_ raw: Int) { mainViewController.debugSetViewMode(raw) }
    func debugGridMove(_ direction: String) { mainViewController.debugGridMove(direction) }
    #endif
    #endif

    /// 把窗口内容渲染成 PNG（Metal 视图会是黑底，其余界面正常）。
    func captureSnapshot(to path: String) {
        guard let window, let content = window.contentView else { return }
        guard let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
        content.cacheDisplay(in: content.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: path))
        NSLog("[HDRViewer] snapshot \(path)")
    }

    /// 调试用：连标题栏与工具栏一起渲染，便于验证窗口 chrome。
    func captureWindowSnapshot(to path: String) {
        guard let window, let frameView = window.contentView?.superview else { return }
        guard let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else { return }
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: path))
        NSLog("[HDRViewer] window snapshot \(path) size=\(frameView.bounds.size)")
    }

    #if DEBUG
    func captureBackdropSnapshot(to path: String) {
        mainViewController.debugCaptureBackdrop(to: path)
    }

    /// 只截网格层：窗口截图在暗色下会被 Metal 残留层污染。
    func captureGridSnapshot(to path: String) {
        mainViewController.debugCaptureGrid(to: path)
    }
    #endif
    #endif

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

    #if DEBUG
    /// 调试用：执行搜索定位，便于脚本验证。
    func debugSearch(_ query: String) {
        mainViewController.debugSearch(query)
    }

    /// 调试用：弹出最近菜单验证内容与挂接（popUp 阻塞在菜单跟踪直到关闭）。
    /// 工具栏自定义视图在窗口可见后的首个布局周期才装进窗口，未就绪时重试。
    func debugOpenRecentMenu(retry: Int = 0) {
        if openClusterControl.window == nil {
            guard retry < 40 else {
                NSLog("[HDRViewer] openrecent: gave up, cluster never entered window ctrl=\(ObjectIdentifier(openClusterControl))")
                return
            }
            NSLog("[HDRViewer] openrecent: cluster not in window, retry=\(retry)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.debugOpenRecentMenu(retry: retry + 1)
            }
            return
        }
        presentRecentMenu(from: openClusterControl, segment: 1)
    }

    func debugToggleSection(_ title: String) {
        mainViewController.debugToggleSection(title)
    }

    func debugHistogramMode(_ rgb: Bool) {
        mainViewController.debugHistogramMode(rgb)
    }

    /// 调试用：向应用队列投递一次按键，验证本地快捷键监听与网格导航。
    /// 字符键用 keyCode 0（监听只看 characters）；控制键必须带真实 keyCode。
    func debugSendKey(_ key: String) {
        guard let window else { return }
        let keyCode: UInt16
        let characters: String
        switch key {
        case "left":
            keyCode = KeyCode.leftArrow
            characters = String(UnicodeScalar(UInt32(NSLeftArrowFunctionKey))!)
        case "right":
            keyCode = KeyCode.rightArrow
            characters = String(UnicodeScalar(UInt32(NSRightArrowFunctionKey))!)
        case "down":
            keyCode = KeyCode.downArrow
            characters = String(UnicodeScalar(UInt32(NSDownArrowFunctionKey))!)
        case "up":
            keyCode = KeyCode.upArrow
            characters = String(UnicodeScalar(UInt32(NSUpArrowFunctionKey))!)
        case "return":
            keyCode = KeyCode.returnKey
            characters = "\r"
        case "escape":
            keyCode = KeyCode.escape
            characters = "\u{1b}"
        default:
            keyCode = 0
            characters = key
        }
        let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        )
        if let event {
            NSApp.postEvent(event, atStart: false)
        }
    }

    /// 调试用：向应用队列投递一次 F 键，验证禅模式监听。
    func debugSendZenKey() { debugSendKey("f") }
    #endif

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
    private func presentRecentMenu(from control: NSSegmentedControl, segment: Int) {
        mainViewController.rebuildRecentMenu(into: recentMenu)
        let mouse = NSEvent.mouseLocation  // 屏幕坐标（左下原点）
        recentMenu.popUp(positioning: nil, at: NSPoint(x: mouse.x + 4, y: mouse.y - 4), in: nil)
    }

    /// 单按钮显示「下一步动作」：单张时显示网格图标，网格时显示单张图标。
    private func updateViewModeToolbarItem() {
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
    private func updateFilmstripToggleItem() {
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

extension MainWindowController: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(toggleDebugInfo(_:)):
            menuItem.title = mainViewController.showsDebugInfo
                ? L10n.t("隐藏 HUD", "Hide HUD")
                : L10n.t("显示 HUD", "Show HUD")
            menuItem.state = mainViewController.showsDebugInfo ? .on : .off
        case #selector(toggleSelfFusion(_:)):
            menuItem.state = DecodePreferences.useSelfFusion ? .on : .off
        case #selector(setMemoryCacheLimit(_:)):
            let value = (menuItem.representedObject as? NSNumber)?.intValue ?? -1
            menuItem.state = value == MemoryCachePreferences.storedValue ? .on : .off
        case #selector(setZoomMode(_:)):
            let value = (menuItem.representedObject as? NSNumber)?.intValue ?? -1
            menuItem.state = value == ViewPreferences.zoomMode.rawValue ? .on : .off
        case #selector(setViewMode(_:)):
            let value = (menuItem.representedObject as? NSNumber)?.intValue ?? -1
            menuItem.state = value == mainViewController.viewMode.rawValue ? .on : .off
        case #selector(setBackground(_:)):
            let value = (menuItem.representedObject as? NSNumber)?.intValue ?? -1
            menuItem.state = value == ViewPreferences.background.rawValue ? .on : .off
        case #selector(setThumbnailSize(_:)):
            let value = (menuItem.representedObject as? NSNumber)?.intValue ?? -1
            menuItem.state = value == ViewPreferences.thumbnailSize.rawValue ? .on : .off
        case #selector(toggleSidebar(_:)):
            menuItem.title = mainViewController.isSidebarCollapsed
                ? L10n.t("显示目录栏", "Show Sidebar")
                : L10n.t("隐藏目录栏", "Hide Sidebar")
        case #selector(toggleMetadata(_:)):
            menuItem.title = mainViewController.isMetadataHidden
                ? L10n.t("显示信息面板", "Show Info Panel")
                : L10n.t("隐藏信息面板", "Hide Info Panel")
        case #selector(toggleZenMode(_:)):
            menuItem.title = mainViewController.isZenMode
                ? L10n.t("退出禅模式", "Exit Zen Mode")
                : L10n.t("禅模式（F）", "Zen Mode (F)")
            menuItem.state = mainViewController.isZenMode ? .on : .off
        case #selector(toggleFilmstripVisibility(_:)):
            menuItem.title = mainViewController.isFilmstripHidden
                ? L10n.t("显示胶片条", "Show Filmstrip")
                : L10n.t("隐藏胶片条", "Hide Filmstrip")
        case #selector(setDecodeDimension(_:)):
            let value = (menuItem.representedObject as? NSNumber)?.intValue ?? -1
            menuItem.state = value == DecodePreferences.maxDecodeDimension ? .on : .off
        case #selector(setAppearance(_:)):
            let value = (menuItem.representedObject as? NSNumber)?.intValue ?? -1
            menuItem.state = value == AppearancePreferences.mode.rawValue ? .on : .off
        default:
            break
        }
        return true
    }
}

// MARK: - 工具栏

private extension NSToolbarItem.Identifier {
    static let sidebarToggle = NSToolbarItem.Identifier("HDRViewer.toolbar.sidebar")
    static let openGroup = NSToolbarItem.Identifier("HDRViewer.toolbar.opengroup")
    static let openFolder = NSToolbarItem.Identifier("HDRViewer.toolbar.open")
    static let recentFolders = NSToolbarItem.Identifier("HDRViewer.toolbar.recent")
    static let status = NSToolbarItem.Identifier("HDRViewer.toolbar.status")
    static let viewMode = NSToolbarItem.Identifier("HDRViewer.toolbar.viewmode")
    static let hudToggle = NSToolbarItem.Identifier("HDRViewer.toolbar.hud")
    static let inspectorToggle = NSToolbarItem.Identifier("HDRViewer.toolbar.inspector")
    static let filmstripToggle = NSToolbarItem.Identifier("HDRViewer.toolbar.filmstrip")
    static let zoomMode = NSToolbarItem.Identifier("HDRViewer.toolbar.zoom")
    /// −/+ 自由缩放按钮组（NSToolbarItemGroup 渲染成一体）。
    static let zoomStepper = NSToolbarItem.Identifier("HDRViewer.toolbar.zoomstepper")
    static let zoomOut = NSToolbarItem.Identifier("HDRViewer.toolbar.zoomout")
    static let zoomIn = NSToolbarItem.Identifier("HDRViewer.toolbar.zoomin")
}

extension MainWindowController: NSToolbarDelegate {
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // 刷新不在工具栏：自动刷新（FSEvents 增量）是主路径，兜底用「文件 → 刷新 ⌘R」。
        // 目录栏开关与「打开+最近」之间用 .space 断开布局；打开簇用分段控件
        // 合体（macOS 26 工具栏相邻项不会自动成组）。
        // .inspectorTrackingSeparator 放最右：右侧按钮停在面板左缘而非盖在
        // 面板上；面板收起时自动贴回窗口右缘。
        [
            .sidebarTrackingSeparator, .sidebarToggle, .space, .openGroup, .flexibleSpace,
            .viewMode, .status, .zoomMode, .zoomStepper, .filmstripToggle, .hudToggle, .inspectorToggle,
            .inspectorTrackingSeparator
        ]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            .sidebarTrackingSeparator, .sidebarToggle, .space, .openGroup, .flexibleSpace,
            .viewMode, .status, .zoomMode, .zoomStepper, .filmstripToggle, .hudToggle, .inspectorToggle,
            .inspectorTrackingSeparator
        ]
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch itemIdentifier {
        case .sidebarToggle:
            return symbolItem(
                itemIdentifier, symbol: "sidebar.leading",
                label: L10n.t("目录栏", "Sidebar"), action: #selector(toggleSidebar(_:))
            )
        case .openGroup:
            // 打开+最近 合成一个单胶囊分段控件（macOS 26 工具栏相邻项各自成圆）。
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = L10n.t("打开", "Open")
            item.paletteLabel = L10n.t("打开", "Open")
            item.toolTip = L10n.t("打开文件夹 / 最近文件夹", "Open Folder / Recent Folders")
            item.view = openClusterControl
            // 溢出菜单形态：宽度不够被折叠时，点「打开」直接执行打开动作。
            // 不设置的话 AppKit 自动派生的菜单项会把 NSMenuItem 当 sender
            // 转发给分段控件的 action，触发 selectedSegment 崩溃。
            let menuForm = NSMenuItem(
                title: L10n.t("打开文件夹…", "Open Folder…"),
                action: #selector(openFolder(_:)),
                keyEquivalent: ""
            )
            menuForm.target = self
            item.menuFormRepresentation = menuForm
            return item
        case .zoomMode:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = L10n.t("缩放适配", "Zoom")
            item.paletteLabel = L10n.t("缩放适配", "Zoom")
            item.toolTip = L10n.t("缩放适配（⌘1 / ⌘2 / ⌘3）与自由缩放（⌘+ / ⌘−）", "Zoom (⌘1/2/3, ⌘+/−)")
            item.view = zoomClusterControl
            item.visibilityPriority = .high
            // 溢出菜单形态：完整的缩放适配子菜单（与「查看」菜单一致），
            // 避免自动派生把 NSMenuItem 当 sender 转给分段控件 action 而崩溃。
            let submenu = NSMenu(title: L10n.t("缩放适配", "Zoom"))
            let modes: [(String, Int)] = [
                (L10n.t("适应窗口", "Fit"), 0),
                (L10n.t("实际像素 1:1", "Actual Pixels 1:1"), 1),
                (L10n.t("填充窗口", "Fill"), 2)
            ]
            for (title, raw) in modes {
                let mi = NSMenuItem(title: title, action: #selector(setZoomMode(_:)), keyEquivalent: "")
                mi.target = self
                mi.representedObject = NSNumber(value: raw)
                submenu.addItem(mi)
            }
            submenu.addItem(.separator())
            let zoomIn = NSMenuItem(title: L10n.t("放大", "Zoom In"), action: #selector(zoomInAction(_:)), keyEquivalent: "")
            zoomIn.target = self
            submenu.addItem(zoomIn)
            let zoomOut = NSMenuItem(title: L10n.t("缩小", "Zoom Out"), action: #selector(zoomOutAction(_:)), keyEquivalent: "")
            zoomOut.target = self
            submenu.addItem(zoomOut)
            let menuForm = NSMenuItem(title: L10n.t("缩放适配", "Zoom"), action: nil, keyEquivalent: "")
            menuForm.submenu = submenu
            item.menuFormRepresentation = menuForm
            return item
        case .inspectorToggle:
            return symbolItem(
                itemIdentifier, symbol: "sidebar.trailing",
                label: L10n.t("信息面板", "Info Panel"), action: #selector(toggleMetadata(_:))
            )
        case .viewMode:
            let item = symbolItem(
                itemIdentifier,
                symbol: "square.grid.2x2",
                label: L10n.t("视图", "View"),
                action: #selector(toggleViewMode(_:))
            )
            viewModeToolbarItem = item
            // 比缩放簇低一档：窗口很窄时先保住现有控制，切换退到溢出菜单，
            // 菜单与 G / E 快捷键仍然可用。
            item.visibilityPriority = .standard
            // 溢出菜单里只保留一个切换项；G / E 与「查看 → 视图模式」仍可直达。
            let menuForm = NSMenuItem(
                title: L10n.t("切换网格 / 单张", "Toggle Grid / Loupe"),
                action: #selector(toggleViewMode(_:)),
                keyEquivalent: ""
            )
            menuForm.target = self
            item.menuFormRepresentation = menuForm
            updateViewModeToolbarItem()
            return item
        case .status:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = L10n.t("状态", "Status")
            item.paletteLabel = L10n.t("状态", "Status")
            item.view = mainViewController.statusToolbarView
            // 加了信息面板 tracking separator 后右侧空间变紧，状态文字
            // 优先级低于其他 .high 按钮，会被最先挤进溢出菜单——提到同级。
            item.visibilityPriority = .high
            return item
        case .hudToggle:
            // 柱状图：HUD 是图像上的数据浮层；与胶片条的底带矩形剪影区分开。
            return symbolItem(
                itemIdentifier, symbol: "chart.bar.fill",
                label: "HUD", action: #selector(toggleDebugInfo(_:))
            )
        case .filmstripToggle:
            let item = symbolItem(
                itemIdentifier, symbol: "rectangle.bottomthird.inset.filled",
                label: L10n.t("胶片条", "Filmstrip"), action: #selector(toggleFilmstripVisibility(_:))
            )
            filmstripToolbarItem = item
            updateFilmstripToggleItem()
            return item
        default:
            return nil
        }
    }

    private func symbolItem(
        _ identifier: NSToolbarItem.Identifier,
        symbol: String,
        label: String,
        action: Selector
    ) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = label
        item.paletteLabel = label
        item.toolTip = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.target = self
        item.action = action
        item.isBordered = true
        // 窗口变窄时也不要把侧栏/检查器开关挤掉。
        item.visibilityPriority = .high
        return item
    }

    private func makeToolbar() -> NSToolbar {
        let toolbar = NSToolbar(identifier: "HDRViewer.MainToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        recentMenu.delegate = self
        return toolbar
    }
}

extension MainWindowController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === recentMenu else { return }
        mainViewController.rebuildRecentMenu(into: menu)
    }
}

extension MainWindowController: NSToolbarItemValidation {
    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        if item.itemIdentifier == .filmstripToggle {
            // 目录没有直接图片时胶片条整条隐藏，开关无意义。
            return mainViewController.isFilmstripAvailable
        }
        return true
    }
}
