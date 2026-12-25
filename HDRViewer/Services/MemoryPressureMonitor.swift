import Foundation

enum MemoryPressureLevel: Equatable {
    case normal
    case warning
    case critical
}

/// 系统内存压力观察器。事件在主线程回调；预取层只读 `shouldPausePrefetch`。
/// 多个窗口各自注册观察者，互不覆盖。
final class MemoryPressureMonitor {
    static let shared = MemoryPressureMonitor()

    private(set) var level: MemoryPressureLevel = .normal
    private var handlers: [Int: (MemoryPressureLevel) -> Void] = [:]
    private var nextToken = 0
    private var source: DispatchSourceMemoryPressure?

    private init() {}

    @discardableResult
    func addObserver(_ handler: @escaping (MemoryPressureLevel) -> Void) -> Int {
        nextToken &+= 1
        let token = nextToken
        handlers[token] = handler
        return token
    }

    func removeObserver(_ token: Int) {
        handlers.removeValue(forKey: token)
    }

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
            let callbacks = Array(self.handlers.values)
            for handler in callbacks {
                handler(next)
            }
        }
        source.activate()
        self.source = source
    }

    deinit {
        source?.cancel()
    }
}
