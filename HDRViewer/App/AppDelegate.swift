import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowControllers: [MainWindowController] = []
    /// Launch Services 可能在 applicationDidFinishLaunching 之前送来打开事件。
    private var pendingOpenURL: URL?
    private var launchCompleted = false

    override init() {
        super.init()
        // 尽早注册；Finder 扩展可能在这个进程刚启动后发通知。
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleOpenPathNotification(_:)),
            name: Notification.Name("com.yunlu.HDRViewer.openPath"),
            object: nil
        )
    }

    @objc private func handleOpenPathNotification(_ notification: Notification) {
        guard let path = notification.object as? String, !path.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            self?.handleOpenURLs([URL(fileURLWithPath: path)])
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 外观可在「设置 → 外观」里切换，默认跟随系统。
        AppearancePreferences.apply()
        buildMenu()
        let controller = makeWindowController(restoringFrame: true)
        controller.showWindow(nil)
        launchCompleted = true
        NSLog("[HDRViewer] window opened, count=\(openWindowControllers().count)")

        // 命令行传目录或图片文件：`HDRViewer <path>`
        // Release 版同样生效，便于脚本化冒烟与打包后验证。
        let arguments = Array(CommandLine.arguments.dropFirst())
        if let pendingOpenURL {
            self.pendingOpenURL = nil
            controller.openURL(at: pendingOpenURL)
        } else if let index = arguments.firstIndex(of: "--open-path"),
                  arguments.indices.contains(index + 1) {
            controller.openURL(at: URL(fileURLWithPath: arguments[index + 1]))
        } else if let path = arguments.first(where: {
            !$0.hasPrefix("-") && FileManager.default.fileExists(atPath: $0)
        }) {
            controller.openURL(at: URL(fileURLWithPath: path))
        }

        #if DEBUG
        // 调试用：指定窗口内容尺寸，例如 --window-size 1100x720。
        if let index = arguments.firstIndex(of: "--window-size"), arguments.count > index + 1 {
            let parts = arguments[index + 1].split(separator: "x")
            if parts.count == 2,
               let width = Double(parts[0]),
               let height = Double(parts[1]) {
                controller.setWindowContentSize(NSSize(width: width, height: height))
            }
        }

        // 调试用：按标题选中目录，便于检查胶片条内容。
        if let index = arguments.firstIndex(of: "--select-folder"), arguments.count > index + 1 {
            let title = arguments[index + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                controller.selectFolder(titled: title)
            }
        }

        // 调试用：串起一串界面操作，例如
        //   --ui-script "folder:sub1,image:d.exr,folder:tree-test,folder:sub1"
        var scriptSteps = 0
        if let index = arguments.firstIndex(of: "--ui-script"), arguments.count > index + 1 {
            let steps = arguments[index + 1].split(separator: ",")
            scriptSteps = steps.count
            let primaryController = controller
            for (offset, step) in steps.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8 + Double(offset) * 0.7) { [weak self] in
                    guard let self else { return }
                    let controller = self.activeWindowController() ?? primaryController
                    if step == "newwindow" {
                        self.newWindow(nil)
                    } else if step == "closewindow" {
                        controller.closeWindow(nil)
                    } else if step.hasPrefix("window:") {
                        let index = (Int(step.dropFirst("window:".count)) ?? 1) - 1
                        let controllers = self.openWindowControllers()
                        if controllers.indices.contains(index) {
                            let target = controllers[index]
                            if target.window?.isMiniaturized == true {
                                target.window?.deminiaturize(nil)
                            }
                            target.window?.makeKeyAndOrderFront(nil)
                        }
                    } else if step.hasPrefix("openpath:") {
                        controller.openURL(at: URL(fileURLWithPath: String(step.dropFirst("openpath:".count))))
                    } else if step.hasPrefix("menu:") {
                        let selector = NSSelectorFromString(String(step.dropFirst("menu:".count)) + ":")
                        NSApp.sendAction(selector, to: nil, from: nil)
                    } else if step.hasPrefix("folder:") {
                        controller.selectFolder(titled: String(step.dropFirst("folder:".count)))
                    } else if step.hasPrefix("image:") {
                        controller.selectImage(named: String(step.dropFirst("image:".count)))
                    } else if step.hasPrefix("click:") {
                        controller.clickFolder(titled: String(step.dropFirst("click:".count)))
                    } else if step == "copyall" {
                        controller.copyMetadata()
                    } else if step.hasPrefix("zoom:") {
                        controller.setZoom(Int(step.dropFirst("zoom:".count)) ?? 0)
                    } else if step == "zoomin" {
                        controller.zoomInAction(nil)
                    } else if step == "zoomout" {
                        controller.zoomOutAction(nil)
                    } else if step == "dblclick" {
                        controller.debugDoubleClickImage()
                    } else if step == "openrecent" {
                        controller.debugOpenRecentMenu()
                    } else if step.hasPrefix("bg:") {
                        controller.setBg(Int(step.dropFirst("bg:".count)) ?? 0)
                    } else if step.hasPrefix("thumb:") {
                        controller.setThumb(Int(step.dropFirst("thumb:".count)) ?? 0)
                    } else if step == "collapse-meta" {
                        controller.toggleMetaCollapse()
                    } else if step == "showstrip" {
                        controller.setFilmstripHidden(false)
                    } else if step == "hidestrip" {
                        controller.setFilmstripHidden(true)
                    } else if step == "collapsestrip" {
                        controller.toggleFilmstrip()
                    } else if step == "grid" {
                        controller.debugSetViewMode(ViewPreferences.ViewMode.grid.rawValue)
                    } else if step == "loupe" {
                        controller.debugSetViewMode(ViewPreferences.ViewMode.loupe.rawValue)
                    } else if step.hasPrefix("gridmove:") {
                        controller.debugGridMove(String(step.dropFirst("gridmove:".count)))
                    } else if step == "debuginfo" {
                        controller.toggleDebugInfo(nil)
                    } else if step == "zen" {
                        controller.toggleZenMode(nil)
                    } else if step == "keyf" {
                    #if DEBUG
                        controller.debugSendZenKey()
                    #endif
                    } else if step.hasPrefix("key:") {
                    #if DEBUG
                        controller.debugSendKey(String(step.dropFirst("key:".count)))
                    #endif
                    } else if step.hasPrefix("search:") {
                    #if DEBUG
                        controller.debugSearch(String(step.dropFirst("search:".count)))
                    #endif
                    } else if step.hasPrefix("section:") {
                    #if DEBUG
                        controller.debugToggleSection(String(step.dropFirst("section:".count)))
                    #endif
                    } else if step.hasPrefix("histogram:") {
                    #if DEBUG
                        controller.debugHistogramMode(step == "histogram:rgb")
                    #endif
                    } else if step.hasPrefix("appearance:") {
                        let value = String(step.dropFirst("appearance:".count))
                        let mode: AppearancePreferences.Mode = value == "light" ? .light : value == "dark" ? .dark : .system
                        // 调试步骤不持久化：同 bundle ID 共享真实 defaults。
                        controller.setAppearanceMode(mode, persist: false)
                    } else if step == "togglesidebar" {
                        controller.toggleSidebar(nil)
                    } else if step.hasPrefix("edge:") {
                        let d = Double(step.dropFirst("edge:".count)) ?? 0
                        controller.dragSidebarEdge(by: CGFloat(d))
                    } else if step.hasPrefix("realedge:") {
                        let d = Double(step.dropFirst("realedge:".count)) ?? 0
                        controller.realDragSidebarEdge(by: CGFloat(d))
                    } else if step == "togglemeta" {
                        // 调试路径，不持久化 MetadataHidden。
                        controller.toggleMetaCollapse()
                    } else if step == "scrollmeta" {
                        controller.scrollMetadataToBottom()
                    } else if step == "right" {
                        controller.sendArrowKey(forward: true)
                    } else if step == "left" {
                        controller.sendArrowKey(forward: false)
                    } else if step == "rotate" {
                        controller.rotateImageRight(nil)
                    } else if step == "trash" {
                        controller.trashCurrentImage()
                    }
                }
            }
        }

        #if DEBUG
        if arguments.contains("--hide-meta") {
            // 调试路径（toggleMetaCollapse），不持久化 MetadataHidden。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { controller.toggleMetaCollapse() }
        }
        if arguments.contains("--hide-strip") {
            // 调试路径（debugSetFilmstripHidden），不持久化 FilmstripHidden。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { controller.setFilmstripHidden(true) }
        }
        #endif

        // 调试用：折叠胶片条，便于检查收起后的布局。
        if arguments.contains("--collapse-strip") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                controller.toggleFilmstrip()
            }
        }

        // 调试用：把窗口内容渲染成 PNG，便于检查界面。用法：
        //   HDRViewer <folder> --snapshot /tmp/ui.png
        if let index = arguments.firstIndex(of: "--snapshot"), arguments.count > index + 1 {
            let path = arguments[index + 1]
            let delay = max(2.0, 1.0 + Double(scriptSteps) * 0.7 + 1.0)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                (self?.activeWindowController() ?? controller).captureSnapshot(to: path)
                NSApp.terminate(nil)
            }
        }

        // 调试用：连标题栏/工具栏一起渲染，检查窗口 chrome。
        if let index = arguments.firstIndex(of: "--window-snapshot"), arguments.count > index + 1 {
            let path = arguments[index + 1]
            let delay = max(2.0, 1.0 + Double(scriptSteps) * 0.7 + 1.0)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                (self?.activeWindowController() ?? controller).captureWindowSnapshot(to: path)
                NSApp.terminate(nil)
            }
        }

        if let index = arguments.firstIndex(of: "--backdrop-snapshot"), arguments.count > index + 1 {
            let path = arguments[index + 1]
            let delay = max(2.0, 1.0 + Double(scriptSteps) * 0.7 + 1.0)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                (self?.activeWindowController() ?? controller).captureBackdropSnapshot(to: path)
                NSApp.terminate(nil)
            }
        }

        // 调试用：只渲染网格层，用于亮/暗验收。用法：
        //   HDRViewer <folder> --ui-script "grid" --grid-snapshot /tmp/grid.png
        if let index = arguments.firstIndex(of: "--grid-snapshot"), arguments.count > index + 1 {
            let path = arguments[index + 1]
            let delay = max(2.0, 1.0 + Double(scriptSteps) * 0.7 + 1.0)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                (self?.activeWindowController() ?? controller).captureGridSnapshot(to: path)
                NSApp.terminate(nil)
            }
        }
        #endif

        NSApp.activate(ignoringOtherApps: true)
    }

    /// 支持 `open -b com.yunlu.HDRViewer ~/Pictures`、Finder「打开方式」、Dock 拖放；
    /// 目录和多张图里的第一张都交给 `openURL` 分流。
    func application(_ application: NSApplication, open urls: [URL]) {
        handleOpenURLs(urls)
    }

    /// 旧式单文件打开事件；Finder 的「打开方式」和 NSWorkspace 打开单个
    /// 文件/文件夹时可能走这里，而不是 `open urls`。
    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        handleOpenURLs([URL(fileURLWithPath: filename)])
        return true
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        handleOpenURLs(filenames.map { URL(fileURLWithPath: $0) })
    }

    private func handleOpenURLs(_ urls: [URL]) {
        guard let rawURL = urls.first else { return }
        let url = Self.resolveOpenURL(rawURL) ?? rawURL
        guard launchCompleted else {
            if pendingOpenURL == nil { pendingOpenURL = url }
            return
        }
        // 默认空窗口直接接收外部打开；已有内容则新开窗口，避免覆盖当前浏览。
        if let controller = activeWindowController(),
           !controller.mainViewController.hasOpenFolder {
            controller.openURL(at: url)
            return
        }
        showNewWindow(opening: url)
    }

    // MARK: - 多窗口

    /// 未关闭且仍有窗口的控制器，按创建顺序排列。
    private func openWindowControllers() -> [MainWindowController] {
        windowControllers.filter { !$0.isClosed && $0.window != nil }
    }

    /// 当前键盘窗口对应的控制器；没有可用窗口时返回 nil。
    private func activeWindowController() -> MainWindowController? {
        if let key = NSApp.keyWindow?.windowController as? MainWindowController, !key.isClosed {
            return key
        }
        if let main = NSApp.mainWindow?.windowController as? MainWindowController, !main.isClosed {
            return main
        }
        return openWindowControllers().last
    }

    @discardableResult
    private func makeWindowController(restoringFrame: Bool) -> MainWindowController {
        let controller = MainWindowController(restoringFrame: restoringFrame)
        controller.onClose = { [weak self, weak controller] in
            guard let self, let controller else { return }
            // 关窗回调里直接释放可能打断 AppKit 的关闭流程，延后一拍移除。
            DispatchQueue.main.async {
                self.windowControllers.removeAll { $0 === controller }
                NSLog("[HDRViewer] window closed, remaining=\(self.openWindowControllers().count)")
            }
        }
        windowControllers.append(controller)
        return controller
    }

    @discardableResult
    private func showNewWindow(opening url: URL? = nil) -> MainWindowController {
        let referenceWindow = activeWindowController()?.window
        // 窗口全关后的新窗口恢复上次尺寸；已有窗口时用级联位置避免完全重叠。
        let controller = makeWindowController(restoringFrame: referenceWindow == nil)
        if let referenceWindow {
            controller.cascade(from: referenceWindow)
        }
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        if let url {
            controller.openURL(at: url)
        }
        NSLog("[HDRViewer] window opened, count=\(openWindowControllers().count)")
        return controller
    }

    /// 文件 → 新建窗口（⌘N）。
    @objc func newWindow(_ sender: Any?) {
        showNewWindow()
    }

    /// 无窗口时响应 nil-target 的「打开文件夹…」：先建窗口再弹选择面板。
    @objc func openFolder(_ sender: Any?) {
        let controller = activeWindowController() ?? showNewWindow()
        controller.openFolder(sender)
    }

    /// Finder Sync 扩展通过自定义 URL scheme 传递路径，避免沙盒扩展直接
    /// 用 LaunchServices 打开文件夹时被文件类型注册拦截。
    private static func resolveOpenURL(_ url: URL) -> URL? {
        guard url.scheme?.lowercased() == "hdrviewer",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let path = components.queryItems?.first(where: { $0.name == "path" })?.value,
              !path.isEmpty
        else { return nil }
        return URL(fileURLWithPath: path)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// 关闭全部窗口后点击 Dock 图标：复用隐藏/最小化的窗口，没有则新开一个。
    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        guard !flag else { return true }
        if let controller = openWindowControllers().first,
           let window = controller.window {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
        } else {
            showNewWindow()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        AdjustmentStore.shared.flush()
        PhotoDateResolver.shared.flush()
        for controller in windowControllers where !controller.isClosed {
            controller.mainViewController.flushFolderMemory()
        }
    }

    @objc private func showAboutPanel(_ sender: Any?) {
        let info = buildInfo()
        func value(_ key: String) -> String {
            if let value = info[key] as? String, !value.isEmpty, value != "unknown" {
                return value
            }
            return "unknown"
        }

        let version = value("CFBundleShortVersionString")
        let build = value("CFBundleVersion")
        let commit = value("BuildCommit")
        let buildTime = value("BuildTime")
        let appPath = Bundle.main.bundleURL.path

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let credits = NSAttributedString(
            string: """
            \(L10n.t("版本", "Version")) \(version) (\(build))
            Commit \(commit)
            \(L10n.t("构建时间", "Built")) \(buildTime)
            \(L10n.t("位置", "Location")) \(appPath)
            """,
            attributes: [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph
            ]
        )
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: credits,
            .applicationName: "HDRViewer for Mac"
        ])
    }

    /// Xcode 的 Info.plist 处理可能晚于构建脚本，资源里的快照是可靠回退。
    private func buildInfo() -> [String: Any] {
        var info = Bundle.main.infoDictionary ?? [:]
        guard let url = Bundle.main.url(forResource: "BuildInfo", withExtension: "plist"),
              let data = try? Data(contentsOf: url),
              let snapshot = try? PropertyListSerialization.propertyList(
                  from: data,
                  options: [],
                  format: nil
              ) as? [String: Any]
        else { return info }

        for (key, value) in snapshot {
            let current = info[key] as? String
            if current == nil || current?.isEmpty == true || current == "unknown" {
                info[key] = value
            }
        }
        return info
    }

    private func buildMenu() {
        let mainMenu = NSMenu()

        func modeItem(_ title: String, action: Selector, raw: Int, key: String = "") -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = nil
            item.representedObject = NSNumber(value: raw)
            return item
        }

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        let aboutItem = NSMenuItem(
            title: L10n.t("关于 HDRViewer for Mac", "About HDRViewer for Mac"),
            action: #selector(showAboutPanel(_:)),
            keyEquivalent: ""
        )
        aboutItem.target = self
        appMenu.addItem(aboutItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L10n.t("退出 HDRViewer for Mac", "Quit HDRViewer for Mac"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        let fileMenuItem = NSMenuItem(title: L10n.t("文件", "File"), action: nil, keyEquivalent: "")
        mainMenu.addItem(fileMenuItem)
        let fileMenu = NSMenu(title: L10n.t("文件", "File"))
        let newWindowItem = NSMenuItem(
            title: L10n.t("新建窗口", "New Window"),
            action: #selector(newWindow(_:)),
            keyEquivalent: "n"
        )
        newWindowItem.target = self
        fileMenu.addItem(newWindowItem)
        let openItem = NSMenuItem(
            title: L10n.t("打开文件夹…", "Open Folder…"),
            action: #selector(MainWindowController.openFolder(_:)),
            keyEquivalent: "o"
        )
        fileMenu.addItem(openItem)
        fileMenu.addItem(.separator())

        let closeWindowItem = NSMenuItem(
            title: L10n.t("关闭窗口", "Close Window"),
            action: #selector(MainWindowController.closeWindow(_:)),
            keyEquivalent: "w"
        )
        fileMenu.addItem(closeWindowItem)
        fileMenu.addItem(.separator())

        let saveItem = NSMenuItem(
            title: L10n.t("另存为…", "Save As…"),
            action: #selector(MainWindowController.saveImage(_:)),
            keyEquivalent: "s"
        )
        saveItem.target = nil
        fileMenu.addItem(saveItem)

        let saveAndDeleteItem = NSMenuItem(
            title: L10n.t("另存为并删除原图…", "Save As and Delete Original…"),
            action: #selector(MainWindowController.saveImageAndDeleteOriginal(_:)),
            keyEquivalent: ""
        )
        saveAndDeleteItem.target = nil
        fileMenu.addItem(saveAndDeleteItem)
        fileMenu.addItem(.separator())

        // 标准 macOS 删除快捷键：⌘⌫（key equivalent 用退格字符）。
        let trashItem = NSMenuItem(
            title: L10n.t("移到废纸篓…", "Move to Trash…"),
            action: #selector(MainWindowController.deleteCurrentImage(_:)),
            keyEquivalent: String(UnicodeScalar(UInt32(NSBackspaceCharacter))!)
        )
        trashItem.keyEquivalentModifierMask = [.command]
        trashItem.target = nil
        fileMenu.addItem(trashItem)
        fileMenuItem.submenu = fileMenu

        // 编辑：搜索框、可选中的元数据值都依赖标准 Edit 菜单提供 Cmd+A/C/V。
        let editMenuItem = NSMenuItem(title: L10n.t("编辑", "Edit"), action: nil, keyEquivalent: "")
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: L10n.t("编辑", "Edit"))
        editMenu.addItem(withTitle: L10n.t("撤销", "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: L10n.t("重做", "Redo"), action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: L10n.t("剪切", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L10n.t("拷贝", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L10n.t("粘贴", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(.separator())
        let findItem = NSMenuItem(
            title: L10n.t("查找", "Find"),
            action: #selector(MainWindowController.focusSearch(_:)),
            keyEquivalent: "f"
        )
        findItem.target = nil
        editMenu.addItem(findItem)
        editMenu.addItem(withTitle: L10n.t("全选", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        let viewMenuItem = NSMenuItem(title: L10n.t("浏览", "Browse"), action: nil, keyEquivalent: "")
        mainMenu.addItem(viewMenuItem)
        let viewMenu = NSMenu(title: L10n.t("浏览", "Browse"))

        let previousItem = NSMenuItem(
            title: L10n.t("上一张", "Previous"),
            action: #selector(MainWindowController.previousImage(_:)),
            keyEquivalent: "["
        )
        previousItem.target = nil

        let nextItem = NSMenuItem(
            title: L10n.t("下一张", "Next"),
            action: #selector(MainWindowController.nextImage(_:)),
            keyEquivalent: "]"
        )
        nextItem.target = nil

        let firstItem = NSMenuItem(
            title: L10n.t("首张（Home）", "First (Home)"),
            action: #selector(MainWindowController.firstImage(_:)),
            keyEquivalent: ""
        )
        firstItem.target = nil

        let lastItem = NSMenuItem(
            title: L10n.t("末张（End）", "Last (End)"),
            action: #selector(MainWindowController.lastImage(_:)),
            keyEquivalent: ""
        )
        lastItem.target = nil

        let refreshItem = NSMenuItem(
            title: L10n.t("刷新", "Refresh"),
            action: #selector(MainWindowController.refresh(_:)),
            keyEquivalent: "r"
        )
        refreshItem.target = nil

        // 动画播放属于当前图的帧播放，收进子菜单；幻灯片有独立菜单。
        let rotateItem = NSMenuItem(title: L10n.t("旋转", "Rotate"), action: nil, keyEquivalent: "")
        let rotateMenu = NSMenu(title: L10n.t("旋转", "Rotate"))
        let rotateLeftItem = NSMenuItem(
            title: L10n.t("向左旋转", "Rotate Left"),
            action: #selector(MainWindowController.rotateImageLeft(_:)),
            keyEquivalent: ""
        )
        rotateLeftItem.target = nil
        let rotateRightItem = NSMenuItem(
            title: L10n.t("向右旋转", "Rotate Right"),
            action: #selector(MainWindowController.rotateImageRight(_:)),
            keyEquivalent: ""
        )
        rotateRightItem.target = nil
        rotateMenu.addItem(rotateLeftItem)
        rotateMenu.addItem(rotateRightItem)
        rotateItem.submenu = rotateMenu

        let animationItem = NSMenuItem(title: L10n.t("动画", "Animation"), action: nil, keyEquivalent: "")
        let animationMenu = NSMenu(title: L10n.t("动画", "Animation"))
        let playItem = NSMenuItem(
            title: L10n.t("播放 / 暂停动画", "Play / Pause Animation"),
            action: #selector(MainWindowController.toggleAnimationPlayback(_:)),
            keyEquivalent: ""
        )
        playItem.target = nil
        let previousFrameItem = NSMenuItem(
            title: L10n.t("上一帧", "Previous Frame"),
            action: #selector(MainWindowController.previousFrame(_:)),
            keyEquivalent: ","
        )
        previousFrameItem.target = nil
        let nextFrameItem = NSMenuItem(
            title: L10n.t("下一帧", "Next Frame"),
            action: #selector(MainWindowController.nextFrame(_:)),
            keyEquivalent: "."
        )
        nextFrameItem.target = nil
        animationMenu.addItem(playItem)
        animationMenu.addItem(.separator())
        animationMenu.addItem(previousFrameItem)
        animationMenu.addItem(nextFrameItem)
        animationItem.submenu = animationMenu

        viewMenu.addItem(previousItem)
        viewMenu.addItem(nextItem)
        viewMenu.addItem(firstItem)
        viewMenu.addItem(lastItem)
        viewMenu.addItem(.separator())
        viewMenu.addItem(rotateItem)
        viewMenu.addItem(animationItem)
        viewMenu.addItem(.separator())
        viewMenu.addItem(refreshItem)
        viewMenuItem.submenu = viewMenu

        // 幻灯片：启动与本次播放设置集中在一个菜单。
        let slideshowMenuItem = NSMenuItem(
            title: L10n.t("幻灯片", "Slideshow"), action: nil, keyEquivalent: ""
        )
        mainMenu.addItem(slideshowMenuItem)
        let slideshowMenu = NSMenu(title: L10n.t("幻灯片", "Slideshow"))

        let slideshowStartItem = NSMenuItem(
            title: L10n.t("幻灯片播放…（P）", "Slideshow… (P)"),
            action: #selector(MainWindowController.toggleSlideshow(_:)),
            keyEquivalent: ""
        )
        slideshowStartItem.target = nil
        slideshowMenu.addItem(slideshowStartItem)
        slideshowMenu.addItem(.separator())

        let shuffleItem = NSMenuItem(
            title: L10n.t("随机播放", "Shuffle"),
            action: #selector(MainWindowController.toggleSlideshowShuffle(_:)),
            keyEquivalent: ""
        )
        shuffleItem.target = nil
        let subfoldersItem = NSMenuItem(
            title: L10n.t("包含子文件夹", "Include Subfolders"),
            action: #selector(MainWindowController.toggleSlideshowSubfolders(_:)),
            keyEquivalent: ""
        )
        subfoldersItem.target = nil
        let immersiveItem = NSMenuItem(
            title: L10n.t("沉浸模式（禅模式 + 全屏）", "Immersive (Zen + Full Screen)"),
            action: #selector(MainWindowController.toggleSlideshowImmersive(_:)),
            keyEquivalent: ""
        )
        immersiveItem.target = nil
        slideshowMenu.addItem(shuffleItem)
        slideshowMenu.addItem(subfoldersItem)
        slideshowMenu.addItem(immersiveItem)
        slideshowMenu.addItem(.separator())

        let intervalItem = NSMenuItem(title: L10n.t("间隔", "Interval"), action: nil, keyEquivalent: "")
        let intervalMenu = NSMenu(title: L10n.t("间隔", "Interval"))
        for seconds in SlideshowPreferences.intervalOptions {
            intervalMenu.addItem(modeItem(
                L10n.t("\(Int(seconds)) 秒", "\(Int(seconds)) s"),
                action: #selector(MainWindowController.setSlideshowInterval(_:)),
                raw: Int(seconds)
            ))
        }
        intervalMenu.addItem(.separator())
        let customIntervalItem = NSMenuItem(
            title: L10n.t("自定义…", "Custom…"),
            action: #selector(MainWindowController.customSlideshowInterval(_:)),
            keyEquivalent: ""
        )
        customIntervalItem.target = nil
        intervalMenu.addItem(customIntervalItem)
        intervalItem.submenu = intervalMenu
        slideshowMenu.addItem(intervalItem)

        let transitionItem = NSMenuItem(title: L10n.t("过渡效果", "Transition"), action: nil, keyEquivalent: "")
        let transitionMenu = NSMenu(title: L10n.t("过渡效果", "Transition"))
        for transition in SlideshowTransition.allCases {
            transitionMenu.addItem(modeItem(
                transition.title,
                action: #selector(MainWindowController.setSlideshowTransition(_:)),
                raw: transition.rawValue
            ))
        }
        transitionItem.submenu = transitionMenu
        slideshowMenu.addItem(transitionItem)
        slideshowMenuItem.submenu = slideshowMenu

        // 查看：可见性 + 显示模式
        let inspectMenuItem = NSMenuItem(title: L10n.t("查看", "View"), action: nil, keyEquivalent: "")
        mainMenu.addItem(inspectMenuItem)
        let inspectMenu = NSMenu(title: L10n.t("查看", "View"))

        // 网格 / 单张：菜单项只显示快捷键提示，按键由 MainWindowController
        // 的本地监听处理，避免纯字母 keyEquivalent 干扰搜索框输入。
        let viewModeMenuItem = NSMenuItem(
            title: L10n.t("视图模式", "View Mode"), action: nil, keyEquivalent: ""
        )
        let viewModeMenu = NSMenu(title: L10n.t("视图模式", "View Mode"))
        viewModeMenu.addItem(modeItem(
            L10n.t("网格视图（G）", "Grid View (G)"),
            action: #selector(MainWindowController.setViewMode(_:)),
            raw: ViewPreferences.ViewMode.grid.rawValue
        ))
        viewModeMenu.addItem(modeItem(
            L10n.t("单张视图（E）", "Loupe View (E)"),
            action: #selector(MainWindowController.setViewMode(_:)),
            raw: ViewPreferences.ViewMode.loupe.rawValue
        ))
        viewModeMenuItem.submenu = viewModeMenu
        inspectMenu.addItem(viewModeMenuItem)
        inspectMenu.addItem(.separator())

        // ⌃⌘S 与系统「切换侧边栏」惯例一致。
        let toggleSidebarItem = NSMenuItem(
            title: L10n.t("显示目录栏", "Show Sidebar"), action: #selector(MainWindowController.toggleSidebar(_:)),
            keyEquivalent: "s")
        toggleSidebarItem.keyEquivalentModifierMask = [.command, .control]
        toggleSidebarItem.target = nil
        let showMetadataItem = NSMenuItem(
            title: L10n.t("显示信息面板", "Show Info Panel"), action: #selector(MainWindowController.toggleMetadata(_:)),
            keyEquivalent: "")
        showMetadataItem.target = nil
        let showFilmstripItem = NSMenuItem(
            title: L10n.t("显示胶片条", "Show Filmstrip"), action: #selector(MainWindowController.toggleFilmstripVisibility(_:)),
            keyEquivalent: "")
        showFilmstripItem.target = nil
        let showHUDItem = NSMenuItem(
            title: L10n.t("显示 HUD", "Show HUD"), action: #selector(MainWindowController.toggleDebugInfo(_:)),
            keyEquivalent: "d")
        showHUDItem.target = nil

        let zenItem = NSMenuItem(
            title: L10n.t("禅模式（F）", "Zen Mode (F)"), action: #selector(MainWindowController.toggleZenMode(_:)),
            keyEquivalent: "")
        zenItem.target = nil

        inspectMenu.addItem(toggleSidebarItem)
        inspectMenu.addItem(showMetadataItem)
        inspectMenu.addItem(showFilmstripItem)
        inspectMenu.addItem(showHUDItem)
        inspectMenu.addItem(zenItem)
        inspectMenu.addItem(.separator())

        // 缩放适配；⌘1/⌘2/⌘3 按菜单顺序切换，工具栏分段控件同步高亮。
        // 放大/缩小是自由缩放动作（⌘+/⌘−，以视图中心为锚点），不是模式。
        let zoomMenuItem = NSMenuItem(title: L10n.t("缩放适配", "Zoom"), action: nil, keyEquivalent: "")
        let zoomMenu = NSMenu(title: L10n.t("缩放适配", "Zoom"))
        zoomMenu.addItem(modeItem(L10n.t("适应窗口", "Fit"), action: #selector(MainWindowController.setZoomMode(_:)), raw: 0, key: "1"))
        zoomMenu.addItem(modeItem(L10n.t("实际像素 1:1", "Actual Pixels 1:1"), action: #selector(MainWindowController.setZoomMode(_:)), raw: 1, key: "2"))
        zoomMenu.addItem(modeItem(L10n.t("填充窗口", "Fill"), action: #selector(MainWindowController.setZoomMode(_:)), raw: 2, key: "3"))
        zoomMenu.addItem(.separator())
        let zoomInItem = NSMenuItem(
            title: L10n.t("放大", "Zoom In"),
            action: #selector(MainWindowController.zoomInAction(_:)),
            keyEquivalent: "+"
        )
        zoomInItem.target = nil
        let zoomOutItem = NSMenuItem(
            title: L10n.t("缩小", "Zoom Out"),
            action: #selector(MainWindowController.zoomOutAction(_:)),
            keyEquivalent: "-"
        )
        zoomOutItem.target = nil
        zoomMenu.addItem(zoomInItem)
        zoomMenu.addItem(zoomOutItem)
        zoomMenuItem.submenu = zoomMenu
        inspectMenu.addItem(zoomMenuItem)

        // 背景样式
        let bgMenuItem = NSMenuItem(title: L10n.t("背景样式", "Background"), action: nil, keyEquivalent: "")
        let bgMenu = NSMenu(title: L10n.t("背景样式", "Background"))
        bgMenu.addItem(modeItem(L10n.t("跟随主题（默认）", "Match Theme (Default)"), action: #selector(MainWindowController.setBackground(_:)), raw: 4))
        bgMenu.addItem(.separator())
        bgMenu.addItem(modeItem(L10n.t("白色", "White"), action: #selector(MainWindowController.setBackground(_:)), raw: 0))
        bgMenu.addItem(modeItem(L10n.t("灰色", "Gray"), action: #selector(MainWindowController.setBackground(_:)), raw: 1))
        bgMenu.addItem(modeItem(L10n.t("黑色", "Black"), action: #selector(MainWindowController.setBackground(_:)), raw: 2))
        bgMenu.addItem(modeItem(L10n.t("自定义…", "Custom…"), action: #selector(MainWindowController.setBackground(_:)), raw: 3))
        bgMenuItem.submenu = bgMenu
        inspectMenu.addItem(bgMenuItem)

        // 缩略图尺寸
        let thumbMenuItem = NSMenuItem(title: L10n.t("缩略图尺寸", "Thumbnail Size"), action: nil, keyEquivalent: "")
        let thumbMenu = NSMenu(title: L10n.t("缩略图尺寸", "Thumbnail Size"))
        thumbMenu.addItem(modeItem(L10n.t("小", "Small"), action: #selector(MainWindowController.setThumbnailSize(_:)), raw: 0))
        thumbMenu.addItem(modeItem(L10n.t("中（跟随条高）", "Medium (filmstrip height)"), action: #selector(MainWindowController.setThumbnailSize(_:)), raw: 1))
        thumbMenu.addItem(modeItem(L10n.t("大", "Large"), action: #selector(MainWindowController.setThumbnailSize(_:)), raw: 2))
        thumbMenuItem.submenu = thumbMenu
        inspectMenu.addItem(thumbMenuItem)

        inspectMenuItem.submenu = inspectMenu

        // 窗口：原生 AppKit 会在菜单尾部自动维护打开窗口列表。
        let windowMenuItem = NSMenuItem(title: L10n.t("窗口", "Window"), action: nil, keyEquivalent: "")
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: L10n.t("窗口", "Window"))
        windowMenu.addItem(NSMenuItem(
            title: L10n.t("最小化", "Minimize"),
            action: #selector(NSWindow.performMiniaturize(_:)),
            keyEquivalent: "m"
        ))
        windowMenu.addItem(NSMenuItem(
            title: L10n.t("缩放", "Zoom"),
            action: #selector(NSWindow.performZoom(_:)),
            keyEquivalent: ""
        ))
        windowMenu.addItem(.separator())
        windowMenu.addItem(NSMenuItem(
            title: L10n.t("前置全部窗口", "Bring All to Front"),
            action: #selector(NSApplication.arrangeInFront(_:)),
            keyEquivalent: ""
        ))
        windowMenuItem.submenu = windowMenu
        NSApp.windowsMenu = windowMenu

        let settingsMenuItem = NSMenuItem(title: L10n.t("设置", "Settings"), action: nil, keyEquivalent: "")
        mainMenu.addItem(settingsMenuItem)
        let settingsMenu = NSMenu(title: L10n.t("设置", "Settings"))

        let appearanceItem = NSMenuItem(title: L10n.t("外观", "Appearance"), action: nil, keyEquivalent: "")
        let appearanceMenu = NSMenu(title: L10n.t("外观", "Appearance"))
        appearanceMenu.addItem(modeItem(
            L10n.t("跟随系统", "System"),
            action: #selector(MainWindowController.setAppearance(_:)),
            raw: AppearancePreferences.Mode.system.rawValue
        ))
        appearanceMenu.addItem(modeItem(
            L10n.t("浅色", "Light"),
            action: #selector(MainWindowController.setAppearance(_:)),
            raw: AppearancePreferences.Mode.light.rawValue
        ))
        appearanceMenu.addItem(modeItem(
            L10n.t("深色", "Dark"),
            action: #selector(MainWindowController.setAppearance(_:)),
            raw: AppearancePreferences.Mode.dark.rawValue
        ))
        appearanceItem.submenu = appearanceMenu
        settingsMenu.addItem(appearanceItem)
        settingsMenu.addItem(.separator())

        let memoryItem = NSMenuItem(title: L10n.t("内存缓存上限", "Memory Cache Limit"), action: nil, keyEquivalent: "")
        let memoryMenu = NSMenu(title: L10n.t("内存缓存上限", "Memory Cache Limit"))

        let automaticItem = NSMenuItem(
            title: L10n.t(
                "自动（\(MemoryCachePreferences.formatted(MemoryCachePreferences.recommendedBytes))）",
                "Auto (\(MemoryCachePreferences.formatted(MemoryCachePreferences.recommendedBytes)))"
            ),
            action: #selector(MainWindowController.setMemoryCacheLimit(_:)),
            keyEquivalent: ""
        )
        automaticItem.target = nil
        automaticItem.representedObject = NSNumber(value: 0)
        automaticItem.state = MemoryCachePreferences.storedValue == 0 ? .on : .off
        memoryMenu.addItem(automaticItem)
        memoryMenu.addItem(.separator())

        for gigabytes in [2, 4, 8, 16, 24, 32] {
            let bytes = gigabytes * 1024 * 1024 * 1024
            let item = NSMenuItem(
                title: MemoryCachePreferences.formatted(bytes),
                action: #selector(MainWindowController.setMemoryCacheLimit(_:)),
                keyEquivalent: ""
            )
            item.target = nil
            item.representedObject = NSNumber(value: bytes)
            item.state = MemoryCachePreferences.storedValue == bytes ? .on : .off
            memoryMenu.addItem(item)
        }

        memoryItem.submenu = memoryMenu
        settingsMenu.addItem(memoryItem)

        let decodeItem = NSMenuItem(title: L10n.t("解码", "Decoding"), action: nil, keyEquivalent: "")
        let decodeMenu = NSMenu(title: L10n.t("解码", "Decoding"))
        for (title, value) in [
            (L10n.t(
                "自动代理（长边 ≤ \(RenderLimits.maxTextureDimension)）",
                "Auto proxy (long edge ≤ \(RenderLimits.maxTextureDimension))"
            ), JXLImageDecoder.defaultProxyMaxDimension),
            (L10n.t("全尺寸（更慢、更占内存）", "Full size (slower, more memory)"), 0)
        ] {
            let item = NSMenuItem(
                title: title,
                action: #selector(MainWindowController.setDecodeDimension(_:)),
                keyEquivalent: ""
            )
            item.target = nil
            item.representedObject = NSNumber(value: value)
            item.state = value == DecodePreferences.maxDecodeDimension ? .on : .off
            decodeMenu.addItem(item)
        }
        decodeMenu.addItem(.separator())
        let selfFusionItem = NSMenuItem(
            title: L10n.t("Gain map 自融合", "Gain Map Self-Fusion"),
            action: #selector(MainWindowController.toggleSelfFusion(_:)),
            keyEquivalent: ""
        )
        selfFusionItem.target = nil
        decodeMenu.addItem(selfFusionItem)
        decodeItem.submenu = decodeMenu
        settingsMenu.addItem(decodeItem)
        settingsMenu.addItem(.separator())

        let prefetchItem = NSMenuItem(title: L10n.t("缓存与预取", "Cache & Prefetch"), action: nil, keyEquivalent: "")
        let prefetchMenu = NSMenu(title: L10n.t("缓存与预取", "Cache & Prefetch"))

        let imagePrefetchItem = NSMenuItem(
            title: L10n.t("图片预取", "Image Prefetch"),
            action: #selector(MainWindowController.toggleImagePrefetch(_:)),
            keyEquivalent: ""
        )
        imagePrefetchItem.target = nil
        imagePrefetchItem.state = PrefetchPreferences.imagePrefetchEnabled ? .on : .off
        prefetchMenu.addItem(imagePrefetchItem)

        let sdrPrefetchItem = NSMenuItem(
            title: L10n.t("AI HDR 邻图预取", "AI HDR Neighbor Prefetch"),
            action: #selector(MainWindowController.toggleSDRToHDRPrefetch(_:)),
            keyEquivalent: ""
        )
        sdrPrefetchItem.target = nil
        sdrPrefetchItem.state = PrefetchPreferences.sdrToHDRPrefetchEnabled ? .on : .off
        prefetchMenu.addItem(sdrPrefetchItem)

        let autoPauseItem = NSMenuItem(
            title: L10n.t("内存压力时暂停预取", "Pause Prefetch Under Memory Pressure"),
            action: #selector(MainWindowController.toggleAutoPausePrefetch(_:)),
            keyEquivalent: ""
        )
        autoPauseItem.target = nil
        autoPauseItem.state = PrefetchPreferences.autoPauseOnMemoryPressure ? .on : .off
        prefetchMenu.addItem(autoPauseItem)

        prefetchMenu.addItem(.separator())
        let clearSDRCacheItem = NSMenuItem(
            title: L10n.t("清理 AI HDR 缓存", "Clear AI HDR Cache"),
            action: #selector(MainWindowController.clearSDRToHDRCache(_:)),
            keyEquivalent: ""
        )
        clearSDRCacheItem.target = nil
        prefetchMenu.addItem(clearSDRCacheItem)

        let clearThumbnailCacheItem = NSMenuItem(
            title: L10n.t("清理缩略图缓存…", "Clear Thumbnail Cache…"),
            action: #selector(MainWindowController.clearThumbnailCache(_:)),
            keyEquivalent: ""
        )
        clearThumbnailCacheItem.target = nil
        prefetchMenu.addItem(clearThumbnailCacheItem)

        let clearScanIndexItem = NSMenuItem(
            title: L10n.t("清理扫描索引…", "Clear Scan Index…"),
            action: #selector(MainWindowController.clearScanIndex(_:)),
            keyEquivalent: ""
        )
        clearScanIndexItem.target = nil
        prefetchMenu.addItem(clearScanIndexItem)

        prefetchItem.submenu = prefetchMenu
        settingsMenu.addItem(prefetchItem)
        settingsMenu.addItem(.separator())

        let finderExtensionItem = NSMenuItem(
            title: L10n.t("Finder 扩展…", "Finder Extension…"),
            action: #selector(MainWindowController.showFinderExtensionSettings(_:)),
            keyEquivalent: ""
        )
        finderExtensionItem.target = nil
        settingsMenu.addItem(finderExtensionItem)
        settingsMenuItem.submenu = settingsMenu

        NSApp.mainMenu = mainMenu
    }
}
