import Cocoa
import FinderSync

/// Finder 右键扩展。
///
/// 注册根目录 `/` 让文件夹和 Finder 空白背景都能拿到菜单；扩展只负责把
/// 当前选中的 URL 交给宿主 App，不在沙盒里读取文件内容。
final class FinderSync: FIFinderSync {
    private let menuTitle = Locale.preferredLanguages.first?.hasPrefix("zh") == true
        ? "在 HDR Viewer 中打开"
        : "Open in HDR Viewer"

    override init() {
        super.init()
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/")]
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        let controller = FIFinderSyncController.default()
        let target: URL?

        switch menuKind {
        case .contextualMenuForItems,
             .contextualMenuForSidebar:
            target = controller.selectedItemURLs()?.first
        case .contextualMenuForContainer:
            target = controller.targetedURL()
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
        menu.addItem(item)
        return menu
    }

    @objc private func openInViewer(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? URL else { return }

        // 不走 NSWorkspace.open(folder, withApplicationAt:)：Finder Sync
        // 在沙盒里用文件 URL 启动主 App 容易被 LaunchServices 的文件类型
        // 注册拦截。改用自定义 scheme，由主 App 解析路径。
        var components = URLComponents()
        components.scheme = "hdrviewer"
        components.host = "open"
        components.queryItems = [
            URLQueryItem(name: "path", value: target.standardizedFileURL.path)
        ]
        guard let url = components.url else {
            NSLog("[HDRViewerFinder] invalid open URL")
            return
        }

        if !NSWorkspace.shared.open(url) {
            NSLog("[HDRViewerFinder] scheme open failed; app may not be launched yet")
            openWithHostApplication(target)
        }
    }

    private func openWithHostApplication(_ target: URL) {
        guard let appURL = hostApplicationURL else {
            NSLog("[HDRViewerFinder] host app not found")
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open(
            [target],
            withApplicationAt: appURL,
            configuration: configuration
        ) { _, error in
            if let error {
                NSLog("[HDRViewerFinder] open failed: \(error.localizedDescription)")
            }
        }
    }

    /// 扩展位于 HDRViewer.app/Contents/PlugIns/HDRViewerFinder.appex。
    /// 优先用 LaunchServices 查 Bundle ID，找不到时沿父目录回到 .app。
    private var hostApplicationURL: URL? {
        if let url = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: "com.yunlu.HDRViewer"
        ) {
            return url
        }

        var url = Bundle.main.bundleURL
        while url.pathExtension != "app", url.path != "/" {
            url.deleteLastPathComponent()
        }
        return url.pathExtension == "app" ? url : nil
    }
}
