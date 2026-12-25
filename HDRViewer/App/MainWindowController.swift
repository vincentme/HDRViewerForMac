import AppKit
import FinderSync

final class MainWindowController: NSWindowController {
    let mainViewController = MainViewController()
    let recentMenu = NSMenu()
    /// 窗口即将关闭：由 AppDelegate 释放控制器并更新窗口计数。
    var onClose: (() -> Void)?
    private(set) var isClosed = false
    private var keyRouter: ViewCommandRouter?
    /// 标题栏双击缩放；工具栏铺满标题栏条带，系统原生行为收不到事件。
    private var titlebarDoubleClickZoom: TitlebarDoubleClickZoom?

    /// 胶片条开关按钮；状态变化时换图标与提示文字。
    weak var filmstripToolbarItem: NSToolbarItem?
    /// 幻灯片启停按钮；播放中换成停止图标。
    weak var slideshowToolbarItem: NSToolbarItem?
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

    convenience init(restoringFrame: Bool = true) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1320, height: 860),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "HDRViewer for Mac"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.backgroundColor = .windowBackgroundColor
        window.minSize = NSSize(width: 1040, height: 700)
        window.isReleasedWhenClosed = false

        self.init(window: window)
        window.delegate = self
        mainViewController.onFolderNameChange = { [weak self] folderName in
            guard let self, let window = self.window else { return }
            window.title = folderName.map { "\($0) — HDRViewer for Mac" } ?? "HDRViewer for Mac"
        }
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
        mainViewController.onSlideshowStateChange = { [weak self] in
            self?.updateSlideshowToolbarItem()
        }
        mainViewController.onRequestImmersiveMode = { [weak self] in
            self?.enterSlideshowImmersiveMode()
        }
        mainViewController.onSlideshowStarted = { [weak self] in
            self?.captureSlideshowPresentation()
        }
        mainViewController.onSlideshowStopped = { [weak self] in
            self?.restoreSlideshowPresentation()
        }
        installKeyRouterIfNeeded()
        installTitlebarDoubleClickZoomIfNeeded()
        window.contentViewController = mainViewController
        window.appearance = AppearancePreferences.mode.appearance
        window.toolbar = makeToolbar()

        // 设置 contentViewController 会把窗口收缩到最小尺寸，尺寸恢复必须放在其后。
        window.setContentSize(NSSize(width: 1320, height: 860))
        window.center()
        if restoringFrame {
            window.setFrameUsingName("HDRViewer.MainWindow")
            window.setFrameAutosaveName("HDRViewer.MainWindow")
        }
    }

    /// 新窗口相对参考窗口向右下错开，并限制在当前屏幕可视区内。
    func cascade(from referenceWindow: NSWindow?) {
        guard let window else { return }
        let size = window.frame.size
        var origin = window.frame.origin
        if let referenceWindow {
            origin = NSPoint(
                x: referenceWindow.frame.minX + 24,
                y: referenceWindow.frame.minY - 24
            )
        }
        if let screen = referenceWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first {
            let visible = screen.visibleFrame
            let maxX = max(visible.minX, visible.maxX - size.width)
            let maxY = max(visible.minY, visible.maxY - size.height)
            origin.x = min(max(origin.x, visible.minX), maxX)
            origin.y = min(max(origin.y, visible.minY), maxY)
        }
        window.setFrame(NSRect(origin: origin, size: size), display: false)
    }

    override func windowDidLoad() {
        super.windowDidLoad()
        window?.makeKeyAndOrderFront(nil)
        installKeyRouterIfNeeded()
    }

    deinit {
        keyRouter?.uninstall()
    }

    /// 窗口级按键路由：网格模式独占方向键 / Return / Esc，zen 单张补充切图与 Return。
    private func installKeyRouterIfNeeded() {
        guard keyRouter == nil else { return }
        let router = ViewCommandRouter(mainViewController: mainViewController)
        router.window = window
        router.toggleZenMode = { [weak self] in self?.toggleZenMode(nil) }
        router.install()
        keyRouter = router
    }

    private func installTitlebarDoubleClickZoomIfNeeded() {
        guard titlebarDoubleClickZoom == nil, let window else { return }
        let handler = TitlebarDoubleClickZoom(window: window)
        handler.install()
        titlebarDoubleClickZoom = handler
    }

    @objc func openFolder(_ sender: Any?) {
        mainViewController.openFolder(sender)
    }

    /// 文件 → 关闭窗口（⌘W）。
    @objc func closeWindow(_ sender: Any?) {
        window?.performClose(sender)
    }

    @objc func saveImage(_ sender: Any?) {
        mainViewController.saveCurrentImage()
    }

    @objc func saveImageAndDeleteOriginal(_ sender: Any?) {
        mainViewController.saveCurrentImageAndDeleteOriginal()
    }

    /// 文件 → 移到废纸篓（⌘⌫）。
    @objc func deleteCurrentImage(_ sender: Any?) {
        mainViewController.deleteCurrentImage()
    }

    @objc func focusSearch(_ sender: Any?) {
        mainViewController.focusSearch()
    }

    @objc func showFinderExtensionSettings(_ sender: Any?) {
        FIFinderSyncController.showExtensionManagementInterface()
    }

    func openFolder(at url: URL) {
        mainViewController.openFolder(at: url)
    }

    /// Finder「打开方式」、Dock 拖放和命令行共用：目录或单张图片。
    func openURL(at url: URL) {
        mainViewController.openURL(at: url)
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
        AppearancePreferences.apply(mode)
        window?.backgroundColor = .windowBackgroundColor
    }

    @objc func togglePlayback(_ sender: Any?) {
        mainViewController.togglePlayback(sender)
    }

    @objc func toggleAnimationPlayback(_ sender: Any?) {
        mainViewController.toggleAnimationPlayback()
    }

    @objc func toggleSlideshow(_ sender: Any?) {
        mainViewController.toggleSlideshowWithSetup()
    }

    @objc func toggleSlideshowShuffle(_ sender: Any?) {
        mainViewController.toggleSlideshowShuffle()
    }

    @objc func toggleSlideshowSubfolders(_ sender: Any?) {
        mainViewController.toggleSlideshowSubfolders()
    }

    @objc func toggleSlideshowImmersive(_ sender: Any?) {
        mainViewController.toggleSlideshowImmersive()
    }

    @objc func setSlideshowInterval(_ sender: Any?) {
        guard let seconds = (sender as? NSMenuItem)?.representedObject as? NSNumber else { return }
        mainViewController.setSlideshowInterval(seconds.doubleValue)
    }

    @objc func customSlideshowInterval(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = L10n.t("幻灯片间隔", "Slideshow Interval")
        alert.informativeText = L10n.t(
            "每张图片停留的秒数（1–120）。",
            "Seconds each image stays on screen (1–120)."
        )
        let field = NSTextField(string: String(format: "%.0f", SlideshowPreferences.interval))
        field.frame = NSRect(x: 0, y: 0, width: 120, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: L10n.t("确定", "OK"))
        alert.addButton(withTitle: L10n.t("取消", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn,
              let seconds = Double(field.stringValue.trimmingCharacters(in: .whitespaces)),
              seconds > 0
        else { return }
        mainViewController.setSlideshowInterval(seconds)
    }

    @objc func setSlideshowTransition(_ sender: Any?) {
        guard let raw = (sender as? NSMenuItem)?.representedObject as? NSNumber,
              let transition = SlideshowTransition(rawValue: raw.intValue)
        else { return }
        mainViewController.setSlideshowTransition(transition)
    }

    @objc func rotateImageLeft(_ sender: Any?) {
        mainViewController.rotateImageLeft(sender)
    }

    @objc func rotateImageRight(_ sender: Any?) {
        mainViewController.rotateImageRight(sender)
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

    @objc func firstImage(_ sender: Any?) {
        mainViewController.selectBoundaryImage(last: false)
    }

    @objc func lastImage(_ sender: Any?) {
        mainViewController.selectBoundaryImage(last: true)
    }

    @objc func toggleMetadata(_ sender: Any?) {
        mainViewController.toggleMetadata()
    }

    @objc func toggleZenMode(_ sender: Any?) {
        // 先按目标状态切换工具栏，再启动侧栏动画；工具栏变化放在动画起点，
        // 避免“侧栏 → 停顿 → 工具栏”的分段收尾。
        let willBeZen: Bool
        if mainViewController.isZenMode {
            willBeZen = false
        } else if mainViewController.isSidebarCollapsed && mainViewController.isMetadataHidden {
            willBeZen = false
        } else {
            willBeZen = true
        }
        let immersive = willBeZen || window?.styleMask.contains(.fullScreen) == true
        setToolbarVisible(!immersive)
        mainViewController.toggleZenMode()
    }

    /// 禅模式和原生全屏都属于沉浸浏览：隐藏工具栏，只留图像。
    /// 退出禅模式或全屏后恢复；全屏退出时若仍在禅模式则继续保持隐藏。
    private func updateToolbarVisibility() {
        let immersive = mainViewController.isZenMode
            || window?.styleMask.contains(.fullScreen) == true
        setToolbarVisible(!immersive)
    }

    /// 幻灯片“沉浸模式”：进入全屏并收起侧栏 / 胶片条 / HUD。
    /// 之后 Esc 退出全屏、F 退出禅模式都只改变窗口状态，不影响幻灯片播放。
    private var immersiveFullScreenRetryCount = 0
    private struct SlideshowPresentationState {
        let fullScreen: Bool
        let zen: Bool
    }
    private var preSlideshowPresentation: SlideshowPresentationState?

    private func captureSlideshowPresentation() {
        preSlideshowPresentation = SlideshowPresentationState(
            fullScreen: window?.styleMask.contains(.fullScreen) == true,
            zen: mainViewController.isZenMode
        )
    }

    /// 停止幻灯片时回到开始播放前的窗口状态，而不是一律退出沉浸模式。
    private func restoreSlideshowPresentation() {
        guard let target = preSlideshowPresentation else { return }
        preSlideshowPresentation = nil

        if target.zen {
            if !mainViewController.isZenMode {
                mainViewController.enterZenMode()
            }
        } else if mainViewController.isZenMode {
            mainViewController.toggleZenMode()
        }

        // 先按目标状态落定工具栏，再处理全屏切换；全屏 delegate 会再校正一次。
        setToolbarVisible(!(target.fullScreen || target.zen))

        let isFullScreen = window?.styleMask.contains(.fullScreen) == true
        if target.fullScreen != isFullScreen, window?.attachedSheet == nil {
            window?.toggleFullScreen(nil)
        }
    }

    private func enterSlideshowImmersiveMode() {
        setToolbarVisible(false)
        mainViewController.enterZenMode()

        guard window?.styleMask.contains(.fullScreen) != true else {
            immersiveFullScreenRetryCount = 0
            return
        }
        // 从设置 sheet 点「开始播放」时，sheet 可能还没完全 detach；
        // 这时直接 toggleFullScreen 会被 AppKit 忽略，等它关完再试。
        if window?.attachedSheet != nil, immersiveFullScreenRetryCount < 10 {
            immersiveFullScreenRetryCount += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.enterSlideshowImmersiveMode()
            }
            return
        }
        immersiveFullScreenRetryCount = 0
        window?.toggleFullScreen(nil)
    }

    /// 工具栏显隐本身不要做动画，否则会和侧栏/胶片条的收放叠在一起。
    private func setToolbarVisible(_ visible: Bool) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            window?.toolbar?.isVisible = visible
        }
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
        let title = hidden
            ? L10n.t("显示胶片条", "Show Filmstrip")
            : L10n.t("隐藏胶片条", "Hide Filmstrip")
        item.image = NSImage(
            systemSymbolName: hidden ? "photo.on.rectangle" : "rectangle.bottomthird.inset.filled",
            accessibilityDescription: title
        )
        item.toolTip = title
        item.isEnabled = mainViewController.isFilmstripAvailable
    }

    func updateSlideshowToolbarItem() {
        guard let item = slideshowToolbarItem else { return }
        let active = mainViewController.isSlideshowActive
        let paused = mainViewController.isSlideshowPaused
        let title: String
        if active {
            title = paused
                ? L10n.t("继续幻灯片", "Resume Slideshow")
                : L10n.t("停止幻灯片", "Stop Slideshow")
        } else {
            title = L10n.t("幻灯片播放…", "Start Slideshow…")
        }
        let symbol = active ? (paused ? "play.fill" : "stop.fill") : "play.rectangle"
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        item.toolTip = title
        item.isEnabled = mainViewController.canStartSlideshow
    }

    @objc func clearThumbnailCache(_ sender: Any?) {
        mainViewController.clearThumbnailCache()
    }

    @objc func clearScanIndex(_ sender: Any?) {
        mainViewController.clearScanIndex()
    }

    @objc func toggleDebugInfo(_ sender: Any?) {
        mainViewController.toggleDebugInfo()
    }

    @objc func toggleSelfFusion(_ sender: Any?) {
        mainViewController.toggleSelfFusion()
    }

    @objc func setMemoryCacheLimit(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? NSNumber else { return }
        let bytes = value.intValue
        let controllers = NSApp.windows
            .compactMap { $0.windowController as? MainWindowController }
            .filter { !$0.isClosed }
        if controllers.contains(where: { $0 === self }) {
            for controller in controllers {
                controller.mainViewController.setMemoryCacheLimit(
                    bytes: bytes,
                    announce: controller === self
                )
            }
        } else {
            mainViewController.setMemoryCacheLimit(bytes: bytes)
        }
    }

    @objc func toggleImagePrefetch(_ sender: Any?) {
        mainViewController.setImagePrefetchEnabled(!PrefetchPreferences.imagePrefetchEnabled)
    }

    @objc func toggleSDRToHDRPrefetch(_ sender: Any?) {
        mainViewController.setSDRToHDRPrefetchEnabled(!PrefetchPreferences.sdrToHDRPrefetchEnabled)
    }

    @objc func toggleAutoPausePrefetch(_ sender: Any?) {
        mainViewController.setAutoPausePrefetch(!PrefetchPreferences.autoPauseOnMemoryPressure)
    }

    @objc func clearSDRToHDRCache(_ sender: Any?) {
        mainViewController.clearSDRToHDRCache()
    }
}

extension MainWindowController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        isClosed = true
        // 关窗不需要恢复全屏 / 禅模式，避免退出过程中触发窗口动画。
        preSlideshowPresentation = nil
        mainViewController.stopSlideshow()
        mainViewController.flushFolderMemory()
        onClose?()
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        updateToolbarVisibility()
        mainViewController.setWindowFullScreen(true)
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        updateToolbarVisibility()
        mainViewController.setWindowFullScreen(false)
    }
}
