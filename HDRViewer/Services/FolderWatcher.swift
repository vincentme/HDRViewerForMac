import Foundation
import CoreServices

/// 一次去抖后的 FSEvents 变更批次。
struct FolderChange {
    /// 本批次涉及的路径（文件或目录）。
    let paths: [String]
    /// 内核丢事件、根目录变更等情况，只能整目录重扫。
    let needsFullRescan: Bool
}

final class FolderWatcher {
    var onChange: ((FolderChange) -> Void)?

    private let queue = DispatchQueue(label: "com.yunlu.HDRViewer.fsevents", qos: .utility)
    private var stream: FSEventStreamRef?
    private var pendingPaths = Set<String>()
    private var pendingFullRescan = false
    private var debounceWorkItem: DispatchWorkItem?

    deinit {
        stop()
    }

    func start(url: URL) {
        stop()

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let paths = [url.path] as CFArray
        let flags = UInt32(
            kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
                | kFSEventStreamCreateFlagWatchRoot
                | kFSEventStreamCreateFlagUseCFTypes
        )

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            folderWatcherCallback,
            &context,
            paths,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.35,
            flags
        ) else {
            NSLog("[HDRViewer] FSEvents: 无法创建 stream")
            return
        }

        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        if !FSEventStreamStart(stream) {
            NSLog("[HDRViewer] FSEvents: 启动失败")
            stop()
            return
        }

        NSLog("[HDRViewer] FSEvents watching \(url.path)")
    }

    func stop() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        pendingPaths.removeAll()
        pendingFullRescan = false

        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    fileprivate func accumulate(paths: [String], needsFullRescan: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingPaths.formUnion(paths)
            self.pendingFullRescan = self.pendingFullRescan || needsFullRescan
            self.scheduleFlush()
        }
    }

    private func scheduleFlush() {
        debounceWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.flush()
        }
        debounceWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: workItem)
    }

    private func flush() {
        let change = FolderChange(
            paths: Array(pendingPaths),
            needsFullRescan: pendingFullRescan
        )
        pendingPaths.removeAll()
        pendingFullRescan = false

        guard change.needsFullRescan || !change.paths.isEmpty else { return }
        onChange?(change)
    }
}

private let folderWatcherCallback: FSEventStreamCallback = { _, info, numEvents, eventPaths, eventFlags, _ in
    guard let info else { return }
    let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()

    // 已设置 kFSEventStreamCreateFlagUseCFTypes，eventPaths 是 CFArray。
    let array = Unmanaged<NSArray>.fromOpaque(eventPaths).takeUnretainedValue()
    guard let paths = array as? [String] else { return }

    var changedPaths: [String] = []
    var needsFullRescan = false

    for index in 0..<numEvents {
        let flags = eventFlags[index]
        if flags & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0
            || flags & UInt32(kFSEventStreamEventFlagUserDropped) != 0
            || flags & UInt32(kFSEventStreamEventFlagKernelDropped) != 0
            || flags & UInt32(kFSEventStreamEventFlagRootChanged) != 0
            || flags & UInt32(kFSEventStreamEventFlagEventIdsWrapped) != 0 {
            needsFullRescan = true
        }

        if index < paths.count {
            changedPaths.append(paths[index])
        }
    }

    watcher.accumulate(paths: changedPaths, needsFullRescan: needsFullRescan)
}
