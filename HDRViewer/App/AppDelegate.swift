import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowController: MainWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let controller = MainWindowController()
        windowController = controller
        buildMenu(openFolderTarget: controller)
        controller.showWindow(nil)

        #if DEBUG
        let arguments = Array(CommandLine.arguments.dropFirst())
        if let path = arguments.first, !path.hasPrefix("-") {
            if arguments.contains("--recursive") {
                controller.setScope(.recursive)
            }
            controller.openFolder(at: URL(fileURLWithPath: path))
        }
        #endif

        NSApp.activate(ignoringOtherApps: true)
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

        viewMenu.addItem(previousItem)
        viewMenu.addItem(nextItem)
        viewMenu.addItem(.separator())
        viewMenu.addItem(refreshItem)
        viewMenuItem.submenu = viewMenu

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
