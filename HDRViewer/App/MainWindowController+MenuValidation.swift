import AppKit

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
        case #selector(toggleSlideshow(_:)):
            if !mainViewController.isSlideshowActive {
                menuItem.title = L10n.t("幻灯片播放…（P）", "Slideshow… (P)")
            } else if mainViewController.isSlideshowPaused {
                menuItem.title = L10n.t("继续幻灯片（P）", "Resume Slideshow (P)")
            } else {
                menuItem.title = L10n.t("停止幻灯片（P）", "Stop Slideshow (P)")
            }
            menuItem.state = mainViewController.isSlideshowActive ? .on : .off
            return mainViewController.canStartSlideshow
        case #selector(toggleSlideshowShuffle(_:)):
            menuItem.state = SlideshowPreferences.shuffle ? .on : .off
        case #selector(toggleSlideshowSubfolders(_:)):
            menuItem.state = SlideshowPreferences.includeSubfolders ? .on : .off
        case #selector(toggleSlideshowImmersive(_:)):
            menuItem.state = SlideshowPreferences.immersive ? .on : .off
        case #selector(rotateImageLeft(_:)), #selector(rotateImageRight(_:)):
            return mainViewController.canRotateImage
        case #selector(deleteCurrentImage(_:)):
            return mainViewController.canDeleteCurrentImage
        case #selector(setSlideshowInterval(_:)):
            let value = (menuItem.representedObject as? NSNumber)?.doubleValue ?? -1
            menuItem.state = abs(value - SlideshowPreferences.interval) < 0.01 ? .on : .off
        case #selector(setSlideshowTransition(_:)):
            let value = (menuItem.representedObject as? NSNumber)?.intValue ?? -1
            menuItem.state = value == SlideshowPreferences.transition.rawValue ? .on : .off
        case #selector(setDecodeDimension(_:)):
            let value = (menuItem.representedObject as? NSNumber)?.intValue ?? -1
            menuItem.state = value == DecodePreferences.maxDecodeDimension ? .on : .off
        case #selector(toggleImagePrefetch(_:)):
            menuItem.state = PrefetchPreferences.imagePrefetchEnabled ? .on : .off
        case #selector(toggleSDRToHDRPrefetch(_:)):
            menuItem.state = PrefetchPreferences.sdrToHDRPrefetchEnabled ? .on : .off
        case #selector(toggleAutoPausePrefetch(_:)):
            menuItem.state = PrefetchPreferences.autoPauseOnMemoryPressure ? .on : .off
        case #selector(setAppearance(_:)):
            let value = (menuItem.representedObject as? NSNumber)?.intValue ?? -1
            menuItem.state = value == AppearancePreferences.mode.rawValue ? .on : .off
        default:
            break
        }
        return true
    }
}
