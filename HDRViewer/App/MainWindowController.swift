import AppKit

final class MainWindowController: NSWindowController {
    private let mainViewController = MainViewController()

    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "HDR Viewer"
        // 胶片条与元数据面板占掉一部分高度，最小窗口相应抬高
        window.minSize = NSSize(width: 980, height: 660)
        window.isReleasedWhenClosed = false

        self.init(window: window)
        window.contentViewController = mainViewController

        // 设置 contentViewController 会把窗口收缩到最小尺寸，尺寸恢复必须放在其后。
        window.setContentSize(NSSize(width: 1280, height: 820))
        window.center()
        window.setFrameUsingName("HDRViewer.MainWindow")
        window.setFrameAutosaveName("HDRViewer.MainWindow")
    }

    override func windowDidLoad() {
        super.windowDidLoad()
        window?.makeKeyAndOrderFront(nil)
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
        let keyCode: UInt16 = forward ? 124 : 123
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
    func dragDivider(left delta: CGFloat) { mainViewController.debugDragDivider(left: delta) }
    func realDragLeft(by delta: CGFloat) { mainViewController.debugRealDragLeft(by: delta) }
    func realDragRight(by delta: CGFloat) { mainViewController.debugRealDragRight(by: delta) }
    func toggleMetaCollapse() { mainViewController.debugToggleMetadataCollapse() }
    func dragSidebarEdge(by delta: CGFloat) { mainViewController.debugDragSidebarEdge(by: delta) }
    func realDragSidebarEdge(by delta: CGFloat) { mainViewController.debugRealDragSidebarEdge(by: delta) }
    #if DEBUG
    func setZoom(_ raw: Int) { mainViewController.debugSetZoom(raw) }
    func setBg(_ raw: Int) { mainViewController.debugSetBackground(raw) }
    func setThumb(_ raw: Int) { mainViewController.debugSetThumb(raw) }
    #endif
    func dragDivider(right delta: CGFloat) { mainViewController.debugDragDivider(right: delta) }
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
    #endif

    @objc func setDecodeDimension(_ sender: NSMenuItem) {
        let value = (sender.representedObject as? NSNumber)?.intValue ?? 0
        mainViewController.setDecodeDimension(value)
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

    @objc func toggleSidebar(_ sender: Any?) {
        mainViewController.toggleSidebar()
    }

    @objc func setZoomMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? Int,
              let mode = ViewPreferences.ZoomMode(rawValue: raw) else { return }
        mainViewController.setZoomMode(mode)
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
            menuItem.state = mainViewController.showsDebugInfo ? .on : .off
        case #selector(toggleSelfFusion(_:)):
            menuItem.state = DecodePreferences.useSelfFusion ? .on : .off
        case #selector(setMemoryCacheLimit(_:)):
            let value = (menuItem.representedObject as? NSNumber)?.intValue ?? -1
            menuItem.state = value == MemoryCachePreferences.storedValue ? .on : .off
        case #selector(setZoomMode(_:)):
            let value = (menuItem.representedObject as? NSNumber)?.intValue ?? -1
            menuItem.state = value == ViewPreferences.zoomMode.rawValue ? .on : .off
        case #selector(setBackground(_:)):
            let value = (menuItem.representedObject as? NSNumber)?.intValue ?? -1
            menuItem.state = value == ViewPreferences.background.rawValue ? .on : .off
        case #selector(setThumbnailSize(_:)):
            let value = (menuItem.representedObject as? NSNumber)?.intValue ?? -1
            menuItem.state = value == ViewPreferences.thumbnailSize.rawValue ? .on : .off
        case #selector(toggleSidebar(_:)):
            menuItem.title = mainViewController.isSidebarCollapsed ? "显示目录栏" : "隐藏目录栏"
        case #selector(toggleMetadata(_:)):
            menuItem.title = mainViewController.isMetadataHidden ? "显示信息面板" : "隐藏信息面板"
        case #selector(toggleFilmstripVisibility(_:)):
            menuItem.title = mainViewController.isFilmstripHidden ? "显示胶片条" : "隐藏胶片条"
        case #selector(setDecodeDimension(_:)):
            let value = (menuItem.representedObject as? NSNumber)?.intValue ?? -1
            menuItem.state = value == DecodePreferences.maxDecodeDimension ? .on : .off
        default:
            break
        }
        return true
    }
}
