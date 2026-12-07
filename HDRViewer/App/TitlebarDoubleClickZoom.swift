import AppKit

/// 标题栏双击缩放。
///
/// 窗口是 `.fullSizeContentView` + 透明标题栏 + 统一工具栏，工具栏的玻璃容器、
/// 自定义项视图（状态文字等）以及全高侧栏的玻璃层铺满了整条标题栏带，
/// 鼠标双击命中的是这些子视图而不是 `NSTitlebarView` 背景，
/// AppKit 因此不把它当作「标题栏双击」，系统的最大化 / 还原不再响应。
///
/// 这里在窗口层拦截标题栏带内的双击：没有点在可交互控件（按钮、输入框、
/// 分段控件等）上时，按系统「双击窗口标题栏以」偏好执行缩放或最小化。
final class TitlebarDoubleClickZoom {
    private weak var window: NSWindow?
    private var monitor: Any?

    init(window: NSWindow) {
        self.window = window
    }

    deinit {
        uninstall()
    }

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            guard let self, self.handle(event) else { return event }
            return nil
        }
    }

    func uninstall() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
    }

    /// 返回 true 表示这次双击已被消费。
    private func handle(_ event: NSEvent) -> Bool {
        guard event.clickCount == 2, let window else { return false }
        guard event.windowNumber == window.windowNumber else { return false }
        guard !window.styleMask.contains(.fullScreen) else { return false }
        guard window.attachedSheet == nil else { return false }

        let point = event.locationInWindow
        // 标题栏带在内容布局区上方；工具栏隐藏时它仍然存在（透明标题栏）。
        guard point.y >= window.contentLayoutRect.maxY else { return false }

        guard let frameView = window.contentView?.superview,
              let hit = frameView.hitTest(point),
              !isInteractiveControl(hit)
        else { return false }

        switch Self.actionPreference {
        case .minimize:
            window.performMiniaturize(nil)
        case .none:
            break
        case .zoom:
            window.performZoom(nil)
        }
        return true
    }

    private enum ActionPreference {
        case zoom
        case minimize
        case none
    }

    /// 系统「双击窗口标题栏以」偏好；未设置时默认为缩放。
    private static var actionPreference: ActionPreference {
        let value = UserDefaults.standard
            .persistentDomain(forName: UserDefaults.globalDomain)?["AppleActionOnDoubleClick"] as? String
        switch value {
        case "Minimize": return .minimize
        case "None": return .none
        default: return .zoom
        }
    }

    /// 工具栏按钮、搜索框、分段控件等本身可交互，双击交给它们自己处理，
    /// 不抢走输入框选词或按钮动作。纯展示的文字标签不算交互控件。
    private func isInteractiveControl(_ view: NSView) -> Bool {
        var current: NSView? = view
        while let candidate = current {
            if let field = candidate as? NSTextField {
                if field.isEditable || field.isSelectable { return true }
            } else if candidate is NSControl {
                return true
            }
            current = candidate.superview
        }
        return false
    }
}
