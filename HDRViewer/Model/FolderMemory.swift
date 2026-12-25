import Foundation

/// 每个目录上次查看的图片：切回目录时优先回到那张。
///
/// 目录被删空或图片消失时按「原索引 → 第一张」的顺序兜底；
/// 条目上限 512，避免长时间浏览后无限增长。传入 fileURL 时跨启动持久化。
final class FolderMemory {
    static let shared = FolderMemory(fileURL: FolderMemory.defaultFileURL())

    private struct Entry: Codable {
        let path: String
        let fileID: Data?
        let index: Int
    }

    private struct Payload: Codable {
        let version: Int
        let order: [String]
        let entries: [String: Entry]
    }

    private let stateLock = NSLock()
    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    private let limit: Int
    private let fileURL: URL?
    private let writeQueue = DispatchQueue(
        label: "com.yunlu.HDRViewer.folderMemory",
        qos: .utility
    )
    private var pendingWrite: DispatchWorkItem?
    private let debounce: TimeInterval

    init(
        fileURL: URL? = nil,
        debounce: TimeInterval = 0.4,
        limit: Int = 512
    ) {
        self.fileURL = fileURL
        self.debounce = debounce
        self.limit = max(1, limit)
        load()
    }

    func remember(_ item: ImageItem, in folder: URL, images: [ImageItem]) {
        let index = images.firstIndex { $0.isSameFile(as: item) } ?? 0
        let key = Self.key(for: folder)
        let entry = Entry(
            path: item.url.path,
            fileID: item.fileID,
            index: index
        )

        stateLock.lock()
        entries[key] = entry
        order.removeAll { $0 == key }
        order.append(key)
        trimLocked()
        stateLock.unlock()

        scheduleWrite()
    }

    func preferredImage(in folder: URL, from images: [ImageItem]) -> ImageItem? {
        guard !images.isEmpty else { return nil }
        let key = Self.key(for: folder)

        stateLock.lock()
        let entry = entries[key]
        stateLock.unlock()

        guard let entry else { return images[0] }

        if let match = images.first(where: {
            $0.url.path == entry.path
                || (entry.fileID != nil && $0.fileID == entry.fileID)
        }) {
            return match
        }

        let index = min(max(entry.index, 0), images.count - 1)
        return images[index]
    }

    func forget(folder: URL) {
        let key = Self.key(for: folder)
        stateLock.lock()
        let removed = entries.removeValue(forKey: key) != nil
        order.removeAll { $0 == key }
        stateLock.unlock()
        if removed {
            scheduleWrite()
        }
    }

    /// 应用退出前调用，跳过 debounce，确保最后一次选择落盘。
    func flush() {
        guard fileURL != nil else { return }
        writeQueue.sync {
            pendingWrite?.cancel()
            pendingWrite = nil
            persistSnapshot()
        }
    }

    private func scheduleWrite() {
        guard fileURL != nil else { return }
        writeQueue.async { [weak self] in
            guard let self else { return }
            self.pendingWrite?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.persistSnapshot()
            }
            self.pendingWrite = work
            self.writeQueue.asyncAfter(
                deadline: .now() + self.debounce,
                execute: work
            )
        }
    }

    private func persistSnapshot() {
        guard let fileURL else { return }

        stateLock.lock()
        let payload = Payload(
            version: 1,
            order: order,
            entries: entries
        )
        stateLock.unlock()

        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(payload)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            NSLog("[HDRViewer] folder memory write failed: \(error.localizedDescription)")
        }
    }

    private func load() {
        guard let fileURL,
              let data = try? Data(contentsOf: fileURL),
              let payload = try? JSONDecoder().decode(Payload.self, from: data),
              payload.version == 1
        else { return }

        stateLock.lock()
        entries = payload.entries
        order = payload.order.filter { payload.entries[$0] != nil }
        for key in payload.entries.keys where !order.contains(key) {
            order.append(key)
        }
        trimLocked()
        stateLock.unlock()
    }

    private func trimLocked() {
        while order.count > limit {
            let oldest = order.removeFirst()
            entries.removeValue(forKey: oldest)
        }
    }

    private static func key(for folder: URL) -> String {
        folder.standardizedFileURL.path
    }

    static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("HDRViewer", isDirectory: true)
            .appendingPathComponent("folder-memory.json")
    }
}
