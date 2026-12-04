import AppKit

extension NSToolbarItem.Identifier {
    static let sidebarToggle = NSToolbarItem.Identifier("HDRViewer.toolbar.sidebar")
    static let openGroup = NSToolbarItem.Identifier("HDRViewer.toolbar.opengroup")
    static let openFolder = NSToolbarItem.Identifier("HDRViewer.toolbar.open")
    static let recentFolders = NSToolbarItem.Identifier("HDRViewer.toolbar.recent")
    static let status = NSToolbarItem.Identifier("HDRViewer.toolbar.status")
    static let viewMode = NSToolbarItem.Identifier("HDRViewer.toolbar.viewmode")
    static let hudToggle = NSToolbarItem.Identifier("HDRViewer.toolbar.hud")
    static let inspectorToggle = NSToolbarItem.Identifier("HDRViewer.toolbar.inspector")
    static let filmstripToggle = NSToolbarItem.Identifier("HDRViewer.toolbar.filmstrip")
    static let slideshow = NSToolbarItem.Identifier("HDRViewer.toolbar.slideshow")
    static let zoomMode = NSToolbarItem.Identifier("HDRViewer.toolbar.zoom")
    /// −/+ 自由缩放按钮组（NSToolbarItemGroup 渲染成一体）。
    static let zoomStepper = NSToolbarItem.Identifier("HDRViewer.toolbar.zoomstepper")
    static let rotateLeft = NSToolbarItem.Identifier("HDRViewer.toolbar.rotateleft")
    static let rotateRight = NSToolbarItem.Identifier("HDRViewer.toolbar.rotateright")
    static let zoomOut = NSToolbarItem.Identifier("HDRViewer.toolbar.zoomout")
    static let zoomIn = NSToolbarItem.Identifier("HDRViewer.toolbar.zoomin")
}

extension MainWindowController: NSToolbarDelegate {
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // 刷新不在工具栏：自动刷新（FSEvents 增量）是主路径，兜底用「浏览 → 刷新 ⌘R」。
        // 目录栏开关与「打开+最近」之间用 .space 断开布局；打开簇用分段控件
        // 合体（macOS 26 工具栏相邻项不会自动成组）。
        // .inspectorTrackingSeparator 放最右：右侧按钮停在面板左缘而非盖在
        // 面板上；面板收起时自动贴回窗口右缘。
        [
            .sidebarTrackingSeparator, .sidebarToggle, .space, .openGroup, .flexibleSpace,
            .status, .viewMode, .slideshow, .zoomMode, .zoomStepper, .rotateLeft, .rotateRight, .filmstripToggle, .hudToggle, .inspectorToggle,
            .inspectorTrackingSeparator
        ]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            .sidebarTrackingSeparator, .sidebarToggle, .space, .openGroup, .flexibleSpace,
            .status, .viewMode, .slideshow, .zoomMode, .zoomStepper, .rotateLeft, .rotateRight, .filmstripToggle, .hudToggle, .inspectorToggle,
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
        case .slideshow:
            let item = symbolItem(
                itemIdentifier, symbol: "play.rectangle",
                label: L10n.t("幻灯片播放…", "Start Slideshow…"),
                action: #selector(toggleSlideshow(_:))
            )
            slideshowToolbarItem = item
            updateSlideshowToolbarItem()
            return item
        case .rotateLeft:
            let item = symbolItem(
                itemIdentifier,
                symbol: "arrow.counterclockwise",
                label: L10n.t("向左旋转", "Rotate Left"),
                action: #selector(rotateImageLeft(_:))
            )
            item.visibilityPriority = .high
            return item
        case .rotateRight:
            let item = symbolItem(
                itemIdentifier,
                symbol: "arrow.clockwise",
                label: L10n.t("向右旋转", "Rotate Right"),
                action: #selector(rotateImageRight(_:))
            )
            item.visibilityPriority = .high
            return item
        default:
            return nil
        }
    }

    func symbolItem(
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

    func makeToolbar() -> NSToolbar {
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
        if item.itemIdentifier == .slideshow {
            return mainViewController.canStartSlideshow
        }
        if item.itemIdentifier == .rotateLeft || item.itemIdentifier == .rotateRight {
            return mainViewController.canRotateImage
        }
        return true
    }
}
