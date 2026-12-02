import Cocoa
import FinderSync
import os

/// Finder 右键扩展。
///
/// 注册根目录 `/` 让文件夹和 Finder 空白背景都能拿到菜单；扩展只负责把
/// 当前选中的 URL 交给宿主 App，不在沙盒里读取文件内容。
final class FinderSync: FIFinderSync {
    private let menuTitle = Locale.preferredLanguages.first?.hasPrefix("zh") == true
        ? "在 HDRViewer for Mac 中打开"
        : "Open in HDRViewer for Mac"
    private let logger = Logger(subsystem: "com.yunlu.HDRViewer", category: "FinderSync")
    /// Finder 通过 IPC 取走菜单后 representedObject 不一定保留，用实例状态兜底。
    private var pendingTarget: URL?

    override init() {
        super.init()
        updateWatchedDirectories()
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didMountNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateWatchedDirectories()
        }
    }

    private func updateWatchedDirectories() {
        var volumes = Set(
            FileManager.default.mountedVolumeURLs(
                includingResourceValuesForKeys: nil,
                options: [.skipHiddenVolumes]
            ) ?? []
        )
        volumes.insert(URL(fileURLWithPath: "/"))
        FIFinderSyncController.default().directoryURLs = volumes
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        let controller = FIFinderSyncController.default()
        let selected = controller.selectedItemURLs()
        let targeted = controller.targetedURL()
        let target: URL?

        switch menuKind {
        case .contextualMenuForItems,
             .contextualMenuForSidebar:
            target = selected?.first ?? targeted
        case .contextualMenuForContainer:
            target = targeted
        default:
            return nil
        }

        guard let target else { return nil }

        let menu = NSMenu(title: "")
        let item = NSMenuItem(
            title: menuTitle,
            action: #selector(openInViewer(_:)),
            keyEquivalent: ""
        )
        item.target = self
        item.representedObject = target
        pendingTarget = target
        menu.addItem(item)
        return menu
    }

    @objc private func openInViewer(_ sender: NSMenuItem) {
        let target = (sender.representedObject as? URL) ?? pendingTarget
        guard let target else {
            logger.error("action target missing")
            return
        }
        guard let appURL = hostApplicationURL else {
            logger.error("host app not found")
            return
        }

        let launchConfiguration = NSWorkspace.OpenConfiguration()
        launchConfiguration.activates = true
        NSWorkspace.shared.openApplication(
            at: appURL,
            configuration: launchConfiguration
        ) { _, error in
            if let error {
                self.logger.error("launch failed: \(error.localizedDescription, privacy: .public)")
            }
            // 冷启动时第一次通知可能早于观察者注册，启动后再补发一次。
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                self.postOpenPath(target.path)
            }
        }
    }

    private func postOpenPath(_ path: String) {
        DistributedNotificationCenter.default().post(
            name: Notification.Name("com.yunlu.HDRViewer.openPath"),
            object: path
        )
    }

    /// 扩展位于 HDRViewer for Mac.app/Contents/PlugIns/HDRViewerFinder.appex。
    /// 必须优先用内嵌关系找到宿主，不能只按 Bundle ID 查，否则可能拿到旧副本。
    private var hostApplicationURL: URL? {
        var url = Bundle.main.bundleURL
        while url.pathExtension != "app", url.path != "/" {
            url.deleteLastPathComponent()
        }
        if url.pathExtension == "app" {
            return url
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.yunlu.HDRViewer")
    }
}
