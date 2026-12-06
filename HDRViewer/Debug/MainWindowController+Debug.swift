import AppKit

#if DEBUG
extension MainWindowController {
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

    /// 调试用：把当前图移到废纸篓，跳过确认弹窗（走真实删除 + 重扫流程）。
    func trashCurrentImage() {
        mainViewController.debugTrashCurrentImage()
    }

    /// 调试用：向应用队列注入一次方向键，走和真实按键相同的路由。
    func sendArrowKey(forward: Bool) {
        debugSendKey(forward ? "right" : "left")
    }

    func toggleMetaCollapse() { mainViewController.debugToggleMetadataCollapse() }
    func dragSidebarEdge(by delta: CGFloat) { mainViewController.debugDragSidebarEdge(by: delta) }
    func realDragSidebarEdge(by delta: CGFloat) { mainViewController.debugRealDragSidebarEdge(by: delta) }
    func setFilmstripHidden(_ hidden: Bool) { mainViewController.debugSetFilmstripHidden(hidden) }
    func setZoom(_ raw: Int) { mainViewController.debugSetZoom(raw) }

    /// 调试用：模拟图像区双击（放大时回适应，未放大时适应 ↔ 1:1）。
    func debugDoubleClickImage() { mainViewController.debugToggleFitActual() }

    /// 调试用：弹出最近菜单验证内容与挂接。
    func debugOpenRecentMenu() { debugOpenRecentMenu(retry: 0) }

    func setBg(_ raw: Int) { mainViewController.debugSetBackground(raw) }
    func setThumb(_ raw: Int) { mainViewController.debugSetThumb(raw) }

    /// 调试用：切换网格 / 单张（不持久化）。
    func debugSetViewMode(_ raw: Int) { mainViewController.debugSetViewMode(raw) }
    func debugGridMove(_ direction: String) { mainViewController.debugGridMove(direction) }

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

    func captureBackdropSnapshot(to path: String) {
        mainViewController.debugCaptureBackdrop(to: path)
    }

    /// 只截网格层：窗口截图在暗色下会被 Metal 残留层污染。
    func captureGridSnapshot(to path: String) {
        mainViewController.debugCaptureGrid(to: path)
    }

    /// 调试用：执行搜索定位，便于脚本验证。
    func debugSearch(_ query: String) {
        mainViewController.debugSearch(query)
    }

    /// 调试用：弹出最近菜单验证内容与挂接（popUp 阻塞在菜单跟踪直到关闭）。
    /// 工具栏自定义视图在窗口可见后的首个布局周期才装进窗口，未就绪时重试。
    func debugOpenRecentMenu(retry: Int) {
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
        var modifiers: NSEvent.ModifierFlags = []
        switch key {
        case "opt-down":
            keyCode = KeyCode.downArrow
            characters = String(UnicodeScalar(UInt32(NSDownArrowFunctionKey))!)
            modifiers = [.option]
        case "opt-up":
            keyCode = KeyCode.upArrow
            characters = String(UnicodeScalar(UInt32(NSUpArrowFunctionKey))!)
            modifiers = [.option]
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
        case "cmd-delete":
            // 真实的 ⌫ 键：keyCode 51、字符 NSDeleteCharacter，⌘ 修饰。
            keyCode = KeyCode.delete
            characters = String(UnicodeScalar(UInt32(NSDeleteCharacter))!)
            modifiers = [.command]
        default:
            keyCode = 0
            characters = key
        }
        let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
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
}
#endif
