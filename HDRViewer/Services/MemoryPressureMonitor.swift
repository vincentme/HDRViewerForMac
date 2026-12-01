import Foundation

enum MemoryPressureLevel: Equatable {
    case normal
    case warning
    case critical
}

/// 系统内存压力观察器。事件在主线程回调；预取层只读 `shouldPausePrefetch`。
final class MemoryPressureMonitor {
    static let shared = MemoryPressureMonitor()

    private(set) var level: MemoryPressureLevel = .normal
    var onChange: ((MemoryPressureLevel) -> Void)?
    private var source: DispatchSourceMemoryPressure?

    private init() {}

    /// 自动暂停策略关闭时，即使系统有压力也不影响预取。
    var shouldPausePrefetch: Bool {
        PrefetchPreferences.autoPauseOnMemoryPressure && level != .normal
    }

    func start() {
        guard source == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.normal, .warning, .critical],
            queue: .main
        )
        source.setEventHandler { [weak self, weak source] in
            guard let self, let source else { return }
            let next: MemoryPressureLevel
            if source.data.contains(.critical) {
                next = .critical
            } else if source.data.contains(.warning) {
                next = .warning
            } else {
                next = .normal
            }
            guard next != self.level else { return }
            self.level = next
            NSLog("[HDRViewer] memory pressure \(next)")
            self.onChange?(next)
        }
        source.activate()
        self.source = source
    }

    deinit {
        source?.cancel()
    }
}
