import Foundation
import CoreServices

final class FolderWatcher {
    var onChange: (() -> Void)?

    private let queue = DispatchQueue(label: "com.yunlu.HDRViewer.fsevents", qos: .utility)
    private var stream: FSEventStreamRef?
    private var watchedURL: URL?
    private var debounceWorkItem: DispatchWorkItem?

    deinit {
        stop()
    }

    func start(url: URL) {
        stop()
        watchedURL = url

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
        watchedURL = nil

        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    fileprivate func handleEvents() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.debounceWorkItem?.cancel()
            let workItem = DispatchWorkItem { [weak self] in
                self?.onChange?()
            }
            self.debounceWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: workItem)
        }
    }
}

private let folderWatcherCallback: FSEventStreamCallback = { _, info, _, _, _, _ in
    guard let info else { return }
    let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
    watcher.handleEvents()
}
