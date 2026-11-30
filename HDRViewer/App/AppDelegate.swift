import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowController: MainWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 外观可在「设置 → 外观」里切换，默认跟随系统。
        AppearancePreferences.apply()
        let controller = MainWindowController()
        windowController = controller
        buildMenu(openFolderTarget: controller)
        controller.showWindow(nil)

        // 命令行传目录：`HDRViewer.app/Contents/MacOS/HDRViewer ~/Pictures`
        // Release 版同样生效，便于脚本化冒烟与打包后验证。
        let arguments = Array(CommandLine.arguments.dropFirst())
        if let path = arguments.first, !path.hasPrefix("-") {
            controller.openFolder(at: URL(fileURLWithPath: path))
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
            for (offset, step) in steps.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8 + Double(offset) * 0.7) {
                    if step.hasPrefix("folder:") {
                        controller.selectFolder(titled: String(step.dropFirst("folder:".count)))
                    } else if step.hasPrefix("image:") {
                        controller.selectImage(named: String(step.dropFirst("image:".count)))
                    } else if step.hasPrefix("click:") {
                        controller.clickFolder(titled: String(step.dropFirst("click:".count)))
                    } else if step == "copyall" {
                        controller.copyMetadata()
                    } else if step.hasPrefix("zoom:") {
                        controller.setZoom(Int(step.dropFirst("zoom:".count)) ?? 0)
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
                    } else if step == "debuginfo" {
                        controller.toggleDebugInfo(nil)
                    } else if step == "zen" {
                        controller.toggleZenMode(nil)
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
                        controller.setAppearanceMode(mode)
                    } else if step == "togglesidebar" {
                        controller.toggleSidebar(nil)
                    } else if step.hasPrefix("edge:") {
                        let d = Double(step.dropFirst("edge:".count)) ?? 0
                        controller.dragSidebarEdge(by: CGFloat(d))
                    } else if step.hasPrefix("realedge:") {
                        let d = Double(step.dropFirst("realedge:".count)) ?? 0
                        controller.realDragSidebarEdge(by: CGFloat(d))
                    } else if step == "togglemeta" {
                        controller.toggleMetadata(nil)
                    } else if step == "scrollmeta" {
                        controller.scrollMetadataToBottom()
                    } else if step == "right" {
                        controller.sendArrowKey(forward: true)
                    } else if step == "left" {
                        controller.sendArrowKey(forward: false)
                    }
                }
            }
        }

        #if DEBUG
        if arguments.contains("--hide-meta") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { controller.toggleMetadata(nil) }
        }
        if arguments.contains("--hide-strip") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { controller.toggleFilmstripVisibility(nil) }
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
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                controller.captureSnapshot(to: path)
                NSApp.terminate(nil)
            }
        }

        // 调试用：连标题栏/工具栏一起渲染，检查窗口 chrome。
        if let index = arguments.firstIndex(of: "--window-snapshot"), arguments.count > index + 1 {
            let path = arguments[index + 1]
            let delay = max(2.0, 1.0 + Double(scriptSteps) * 0.7 + 1.0)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                controller.captureWindowSnapshot(to: path)
                NSApp.terminate(nil)
            }
        }

        if let index = arguments.firstIndex(of: "--backdrop-snapshot"), arguments.count > index + 1 {
            let path = arguments[index + 1]
            let delay = max(2.0, 1.0 + Double(scriptSteps) * 0.7 + 1.0)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                controller.captureBackdropSnapshot(to: path)
                NSApp.terminate(nil)
            }
        }
        #endif

        NSApp.activate(ignoringOtherApps: true)
    }

    /// 支持 `open -a HDR Viewer ~/Pictures`、把文件夹拖到 Dock 图标上。
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first, let windowController else { return }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else { return }
        windowController.openFolder(at: url)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    private func buildMenu(openFolderTarget: MainWindowController) {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于 HDR Viewer", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 HDR Viewer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        let fileMenuItem = NSMenuItem(title: "文件", action: nil, keyEquivalent: "")
        mainMenu.addItem(fileMenuItem)
        let fileMenu = NSMenu(title: "文件")
        let openItem = NSMenuItem(
            title: "打开文件夹…",
            action: #selector(MainWindowController.openFolder(_:)),
            keyEquivalent: "o"
        )
        openItem.target = openFolderTarget
        fileMenu.addItem(openItem)

        let clearCacheItem = NSMenuItem(
            title: "清理缩略图缓存…",
            action: #selector(MainWindowController.clearThumbnailCache(_:)),
            keyEquivalent: ""
        )
        clearCacheItem.target = openFolderTarget
        fileMenu.addItem(.separator())
        fileMenu.addItem(clearCacheItem)
        fileMenuItem.submenu = fileMenu

        // 编辑：搜索框、可选中的元数据值都依赖标准 Edit 菜单提供 Cmd+A/C/V。
        let editMenuItem = NSMenuItem(title: "编辑", action: nil, keyEquivalent: "")
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        let viewMenuItem = NSMenuItem(title: "浏览", action: nil, keyEquivalent: "")
        mainMenu.addItem(viewMenuItem)
        let viewMenu = NSMenu(title: "浏览")

        let previousItem = NSMenuItem(
            title: "上一张",
            action: #selector(MainWindowController.previousImage(_:)),
            keyEquivalent: "["
        )
        previousItem.target = openFolderTarget

        let nextItem = NSMenuItem(
            title: "下一张",
            action: #selector(MainWindowController.nextImage(_:)),
            keyEquivalent: "]"
        )
        nextItem.target = openFolderTarget

        let refreshItem = NSMenuItem(
            title: "刷新",
            action: #selector(MainWindowController.refresh(_:)),
            keyEquivalent: "r"
        )
        refreshItem.target = openFolderTarget

        let playItem = NSMenuItem(
            title: "播放 / 暂停（空格）",
            action: #selector(MainWindowController.togglePlayback(_:)),
            keyEquivalent: ""
        )
        playItem.target = openFolderTarget

        let previousFrameItem = NSMenuItem(
            title: "上一帧",
            action: #selector(MainWindowController.previousFrame(_:)),
            keyEquivalent: ","
        )
        previousFrameItem.target = openFolderTarget

        let nextFrameItem = NSMenuItem(
            title: "下一帧",
            action: #selector(MainWindowController.nextFrame(_:)),
            keyEquivalent: "."
        )
        nextFrameItem.target = openFolderTarget

        viewMenu.addItem(previousItem)
        viewMenu.addItem(nextItem)
        viewMenu.addItem(.separator())
        viewMenu.addItem(playItem)
        viewMenu.addItem(previousFrameItem)
        viewMenu.addItem(nextFrameItem)
        viewMenu.addItem(.separator())
        viewMenu.addItem(refreshItem)
        viewMenuItem.submenu = viewMenu

        // 查看：可见性 + 显示模式
        let inspectMenuItem = NSMenuItem(title: "查看", action: nil, keyEquivalent: "")
        mainMenu.addItem(inspectMenuItem)
        let inspectMenu = NSMenu(title: "查看")

        func modeItem(_ title: String, action: Selector, raw: Int, key: String = "") -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = openFolderTarget
            item.representedObject = NSNumber(value: raw)
            return item
        }

        // ⌃⌘S 与系统「切换侧边栏」惯例一致。
        let toggleSidebarItem = NSMenuItem(
            title: "显示目录栏", action: #selector(MainWindowController.toggleSidebar(_:)),
            keyEquivalent: "s")
        toggleSidebarItem.keyEquivalentModifierMask = [.command, .control]
        toggleSidebarItem.target = openFolderTarget
        let showMetadataItem = NSMenuItem(
            title: "显示信息面板", action: #selector(MainWindowController.toggleMetadata(_:)),
            keyEquivalent: "")
        showMetadataItem.target = openFolderTarget
        let showFilmstripItem = NSMenuItem(
            title: "显示胶片条", action: #selector(MainWindowController.toggleFilmstripVisibility(_:)),
            keyEquivalent: "")
        showFilmstripItem.target = openFolderTarget
        let toggleDebugItem = NSMenuItem(
            title: "调试信息", action: #selector(MainWindowController.toggleDebugInfo(_:)),
            keyEquivalent: "")
        toggleDebugItem.target = openFolderTarget

        let zenItem = NSMenuItem(
            title: "禅模式（F）", action: #selector(MainWindowController.toggleZenMode(_:)),
            keyEquivalent: "")
        zenItem.target = openFolderTarget

        inspectMenu.addItem(toggleSidebarItem)
        inspectMenu.addItem(showMetadataItem)
        inspectMenu.addItem(showFilmstripItem)
        inspectMenu.addItem(zenItem)
        inspectMenu.addItem(.separator())

        // 缩放适配
        let zoomMenuItem = NSMenuItem(title: "缩放适配", action: nil, keyEquivalent: "")
        let zoomMenu = NSMenu(title: "缩放适配")
        zoomMenu.addItem(modeItem("适应窗口", action: #selector(MainWindowController.setZoomMode(_:)), raw: 0))
        zoomMenu.addItem(modeItem("实际像素 1:1", action: #selector(MainWindowController.setZoomMode(_:)), raw: 1))
        zoomMenu.addItem(modeItem("填充窗口", action: #selector(MainWindowController.setZoomMode(_:)), raw: 2))
        zoomMenuItem.submenu = zoomMenu
        inspectMenu.addItem(zoomMenuItem)

        // 背景样式
        let bgMenuItem = NSMenuItem(title: "背景样式", action: nil, keyEquivalent: "")
        let bgMenu = NSMenu(title: "背景样式")
        bgMenu.addItem(modeItem("跟随主题（默认）", action: #selector(MainWindowController.setBackground(_:)), raw: 4))
        bgMenu.addItem(.separator())
        bgMenu.addItem(modeItem("白色", action: #selector(MainWindowController.setBackground(_:)), raw: 0))
        bgMenu.addItem(modeItem("灰色", action: #selector(MainWindowController.setBackground(_:)), raw: 1))
        bgMenu.addItem(modeItem("黑色", action: #selector(MainWindowController.setBackground(_:)), raw: 2))
        bgMenu.addItem(modeItem("自定义…", action: #selector(MainWindowController.setBackground(_:)), raw: 3))
        bgMenuItem.submenu = bgMenu
        inspectMenu.addItem(bgMenuItem)

        // 缩略图尺寸
        let thumbMenuItem = NSMenuItem(title: "缩略图尺寸", action: nil, keyEquivalent: "")
        let thumbMenu = NSMenu(title: "缩略图尺寸")
        thumbMenu.addItem(modeItem("小", action: #selector(MainWindowController.setThumbnailSize(_:)), raw: 0))
        thumbMenu.addItem(modeItem("中（跟随条高）", action: #selector(MainWindowController.setThumbnailSize(_:)), raw: 1))
        thumbMenu.addItem(modeItem("大", action: #selector(MainWindowController.setThumbnailSize(_:)), raw: 2))
        thumbMenuItem.submenu = thumbMenu
        inspectMenu.addItem(thumbMenuItem)

        inspectMenu.addItem(.separator())
        inspectMenu.addItem(toggleDebugItem)
        inspectMenuItem.submenu = inspectMenu

        let settingsMenuItem = NSMenuItem(title: "设置", action: nil, keyEquivalent: "")
        mainMenu.addItem(settingsMenuItem)
        let settingsMenu = NSMenu(title: "设置")

        let appearanceItem = NSMenuItem(title: "外观", action: nil, keyEquivalent: "")
        let appearanceMenu = NSMenu(title: "外观")
        appearanceMenu.addItem(modeItem(
            "跟随系统",
            action: #selector(MainWindowController.setAppearance(_:)),
            raw: AppearancePreferences.Mode.system.rawValue
        ))
        appearanceMenu.addItem(modeItem(
            "浅色",
            action: #selector(MainWindowController.setAppearance(_:)),
            raw: AppearancePreferences.Mode.light.rawValue
        ))
        appearanceMenu.addItem(modeItem(
            "深色",
            action: #selector(MainWindowController.setAppearance(_:)),
            raw: AppearancePreferences.Mode.dark.rawValue
        ))
        appearanceItem.submenu = appearanceMenu
        settingsMenu.addItem(appearanceItem)
        settingsMenu.addItem(.separator())

        let memoryItem = NSMenuItem(title: "内存缓存上限", action: nil, keyEquivalent: "")
        let memoryMenu = NSMenu(title: "内存缓存上限")

        let automaticItem = NSMenuItem(
            title: "自动（\(MemoryCachePreferences.formatted(MemoryCachePreferences.recommendedBytes))）",
            action: #selector(MainWindowController.setMemoryCacheLimit(_:)),
            keyEquivalent: ""
        )
        automaticItem.target = openFolderTarget
        automaticItem.representedObject = NSNumber(value: 0)
        automaticItem.state = MemoryCachePreferences.storedValue == 0 ? .on : .off
        memoryMenu.addItem(automaticItem)
        memoryMenu.addItem(.separator())

        for gigabytes in [2, 4, 8, 16] {
            let bytes = gigabytes * 1024 * 1024 * 1024
            let item = NSMenuItem(
                title: MemoryCachePreferences.formatted(bytes),
                action: #selector(MainWindowController.setMemoryCacheLimit(_:)),
                keyEquivalent: ""
            )
            item.target = openFolderTarget
            item.representedObject = NSNumber(value: bytes)
            item.state = MemoryCachePreferences.storedValue == bytes ? .on : .off
            memoryMenu.addItem(item)
        }

        memoryItem.submenu = memoryMenu
        settingsMenu.addItem(memoryItem)

        let decodeItem = NSMenuItem(title: "大图解码", action: nil, keyEquivalent: "")
        let decodeMenu = NSMenu(title: "大图解码")
        for (title, value) in [
            ("自动代理（长边 ≤ 8192）", JXLImageDecoder.defaultProxyMaxDimension),
            ("全尺寸（更慢、更占内存）", 0)
        ] {
            let item = NSMenuItem(
                title: title,
                action: #selector(MainWindowController.setDecodeDimension(_:)),
                keyEquivalent: ""
            )
            item.target = openFolderTarget
            item.representedObject = NSNumber(value: value)
            item.state = value == DecodePreferences.maxDecodeDimension ? .on : .off
            decodeMenu.addItem(item)
        }
        decodeItem.submenu = decodeMenu
        settingsMenu.addItem(decodeItem)
        settingsMenuItem.submenu = settingsMenu

        let debugMenuItem = NSMenuItem(title: "调试", action: nil, keyEquivalent: "")
        mainMenu.addItem(debugMenuItem)
        let debugMenu = NSMenu(title: "调试")

        let debugInfoItem = NSMenuItem(
            title: "显示 HUD 调试信息",
            action: #selector(MainWindowController.toggleDebugInfo(_:)),
            keyEquivalent: "d"
        )
        debugInfoItem.target = openFolderTarget

        let selfFusionItem = NSMenuItem(
            title: "Gain map 自融合",
            action: #selector(MainWindowController.toggleSelfFusion(_:)),
            keyEquivalent: ""
        )
        selfFusionItem.target = openFolderTarget

        debugMenu.addItem(debugInfoItem)
        debugMenu.addItem(selfFusionItem)
        debugMenuItem.submenu = debugMenu

        NSApp.mainMenu = mainMenu
    }
}
