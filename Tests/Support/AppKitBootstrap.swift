import AppKit

/// 单元测试里创建 `NSView` / `NSImage` 时 AppKit 需要一个 NSApplication。
/// 在测试进程里显式创建一次，避免 xctest 与 AppKit 各自创建实例导致
/// “More than one NSApplication instance was created” 崩溃。
enum AppKitBootstrap {
    static let application: NSApplication = {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        return app
    }()
}
