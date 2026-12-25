import AppKit

/// 窗口级键盘路由。
///
/// - 网格模式：方向键 / Return / Esc 始终由网格处理，不依赖当前第一响应者。
/// - zen 单张：目录栏折叠后第一响应者链失效，左右键切图、Return 进网格。
/// - 文本输入、sheet、带 ⌘/⌃/⌥ 的组合键一律放行。
final class ViewCommandRouter {
    weak var window: NSWindow?
    var toggleZenMode: (() -> Void)?

    private let mainViewController: MainViewController
    private var monitor: Any?

    init(mainViewController: MainViewController) {
        self.mainViewController = mainViewController
    }

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // handle 用 nil 表示“已消费”，不能写 `self?.handle(event) ?? event`：
            // 可选链会把消费返回的 nil 当成 self 不存在，事件会再次漏给响应者。
            guard let self else { return event }
            return self.handle(event)
        }
    }

    func uninstall() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
    }

    private enum ModeNavigationResult {
        case notHandled
        case consumed
        /// 焦点已交给目标视图，让同一个事件继续派发给它处理一次。
        case passThrough
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        switch handleModeNavigation(event) {
        case .consumed:
            return nil
        case .passThrough:
            return event
        case .notHandled:
            break
        }
        if handleDeleteShortcut(event) {
            return nil
        }
        if handleSlideshowSpace(event) {
            return nil
        }
        return handleCharacterShortcut(event)
    }

    /// ⌘⌫：把当前图移到废纸篓。菜单项也声明了同样的快捷键，这里再兜一层，
    /// 保证焦点在目录树 / 网格 / 胶片条时都能稳定命中；文本输入框保持原生的
    /// 「删除到行首」行为。
    private func handleDeleteShortcut(_ event: NSEvent) -> Bool {
        guard let window,
              event.windowNumber == window.windowNumber,
              window.attachedSheet == nil,
              event.keyCode == KeyCode.delete,
              event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
              mainViewController.canDeleteCurrentImage
        else { return false }

        let responder = window.firstResponder
        guard !(responder is NSText || responder is NSTextField) else { return false }

        mainViewController.deleteCurrentImage()
        return true
    }

    /// 幻灯片播放中，空格作为播放 / 暂停；其他情况下空格仍交给动画帧播放。
    /// 返回 true 表示事件已消费；false 表示继续派发。
    private func handleSlideshowSpace(_ event: NSEvent) -> Bool {
        guard event.keyCode == KeyCode.space,
              mainViewController.isSlideshowActive,
              event.windowNumber == window?.windowNumber,
              window?.attachedSheet == nil
        else { return false }

        let responder = window?.firstResponder
        guard !(responder is NSText || responder is NSTextField) else { return false }

        let blocked: NSEvent.ModifierFlags = [.command, .control, .option]
        guard event.modifierFlags.intersection(blocked).isEmpty else { return false }
        if event.isARepeat { return true }

        mainViewController.toggleSlideshowPause()
        return true
    }

    /// 网格 / zen 下的方向键、Return、Esc。
    private func handleModeNavigation(_ event: NSEvent) -> ModeNavigationResult {
        guard let window,
              event.windowNumber == window.windowNumber,
              window.attachedSheet == nil
        else { return .notHandled }

        let responder = window.firstResponder
        guard !(responder is NSText || responder is NSTextField) else { return .notHandled }

        // 目录树自己处理 Return（包括放大时先回到适应）；窗口级路由
        // 不能再处理同一事件，否则会先回到适应、紧接着又被切到网格。
        if KeyCode.isReturn(event.keyCode), responder is ImageOutlineView {
            return .notHandled
        }

        let code = event.keyCode
        if let selectLast = KeyCode.boundarySelection(for: event) {
            guard mainViewController.hasNavigableImages else { return .consumed }
            mainViewController.selectBoundaryImage(last: selectLast)
            return .consumed
        }

        let isArrow = code == KeyCode.leftArrow
            || code == KeyCode.rightArrow
            || code == KeyCode.upArrow
            || code == KeyCode.downArrow
        let isReturn = KeyCode.isReturn(code)
        let isEscape = code == KeyCode.escape
        guard isArrow || isReturn || isEscape else { return .notHandled }

        let blocked: NSEvent.ModifierFlags = [.command, .control, .option]
        guard event.modifierFlags.intersection(blocked).isEmpty else { return .notHandled }

        // 先处理放大状态的 Return：回到适应，不继续切视图。
        if isReturn, mainViewController.returnToFitIfNeeded() {
            return .consumed
        }

        if mainViewController.viewMode == .grid {
            if isArrow {
                guard mainViewController.hasNavigableImages else { return .consumed }
                // 方向键只由网格处理一次；这里只确保焦点在网格上，避免
                // 同样的按键被路由和树/胶片条各处理一遍。
                mainViewController.focusGridForNavigation()
                return .passThrough
            }
            // Return / Esc 都回到单张。必须先让当前事件派发完再切视图，
            // 否则焦点切换后 AppKit 会把同一个事件再发给新的第一响应者。
            DispatchQueue.main.async { [weak self] in
                self?.mainViewController.setViewMode(.loupe)
            }
            return .consumed
        }

        guard mainViewController.isZenMode else { return .notHandled }
        if isReturn {
            // 用 set 而不是 toggle：若事件已被旧的树响应者处理，这里保持幂等。
            DispatchQueue.main.async { [weak self] in
                self?.mainViewController.setViewMode(.grid)
            }
            return .consumed
        }

        // zen 单张：左右切图；上下键留给其他响应者。
        guard isArrow,
              code == KeyCode.leftArrow || code == KeyCode.rightArrow,
              mainViewController.hasNavigableImages
        else { return .notHandled }

        if code == KeyCode.leftArrow {
            mainViewController.selectPreviousImage()
        } else {
            mainViewController.selectNextImage()
        }
        return .consumed
    }

    /// 纯字母快捷键：F 禅模式、G 网格、E 单张、P 幻灯片。
    private func handleCharacterShortcut(_ event: NSEvent) -> NSEvent? {
        guard let window, event.windowNumber == window.windowNumber else { return event }
        guard let key = event.charactersIgnoringModifiers?.lowercased(),
              key == "f" || key == "g" || key == "e" || key == "p"
        else { return event }

        let blocked: NSEvent.ModifierFlags = [.command, .control, .option]
        guard event.modifierFlags.intersection(blocked).isEmpty else { return event }

        let responder = window.firstResponder
        guard !(responder is NSText || responder is NSTextField) else { return event }
        // 弹窗 / sheet 打开时不响应视图快捷键，避免在设置面板后面启动幻灯片。
        guard window.attachedSheet == nil else { return event }

        // 长按只触发一次。
        if event.isARepeat { return nil }

        switch key {
        case "f":
            toggleZenMode?()
        case "g":
            mainViewController.setViewMode(.grid)
        case "e":
            mainViewController.setViewMode(.loupe)
        case "p":
            mainViewController.toggleSlideshow()
        default:
            return event
        }
        return nil
    }

}
