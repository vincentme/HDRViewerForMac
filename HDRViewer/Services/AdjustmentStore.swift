import Foundation

/// 按图片持久化基础调整参数。
///
/// key 使用 `ImageIdentity.cacheKey`（文件 ID + 修改时间），所以同一文件在
/// 不同目录/改名后仍能命中；内容修改后会换 key，不会把旧调整套到新内容上。
final class AdjustmentStore {
    static let shared = AdjustmentStore()

    private struct Record: Codable {
        var adjustments: ImageAdjustments
        var updatedAt: Date
    }

    private struct Payload: Codable {
        var version: Int
        var entries: [String: Record]
    }

    private let stateLock = NSLock()
    private var entries: [String: Record] = [:]
    private let fileURL: URL
    private let writeQueue = DispatchQueue(
        label: "com.yunlu.HDRViewer.adjustments",
        qos: .utility
    )
    private var pendingWrite: DispatchWorkItem?
    private let debounce: TimeInterval
    private let maxEntries = 4096

    init(
        fileURL: URL = AdjustmentStore.defaultFileURL(),
        debounce: TimeInterval = 0.4
    ) {
        self.fileURL = fileURL
        self.debounce = debounce
        load()
    }

    func adjustments(for item: ImageItem) -> ImageAdjustments {
        let key = item.identity.cacheKey
        stateLock.lock()
        defer { stateLock.unlock() }
        return entries[key]?.adjustments ?? .identity
    }

    func set(_ adjustments: ImageAdjustments, for item: ImageItem) {
        let key = item.identity.cacheKey
        let value = adjustments.clamped()
        var changed = false

        stateLock.lock()
        if value.isIdentity {
            if entries.removeValue(forKey: key) != nil {
                changed = true
            }
        } else {
            entries[key] = Record(adjustments: value, updatedAt: Date())
            trimLocked()
            changed = true
        }
        stateLock.unlock()

        if changed {
            scheduleWrite()
        }
    }

    func remove(for item: ImageItem) {
        set(.identity, for: item)
    }

    /// 应用退出前调用，跳过 debounce，确保最后一次调整落盘。
    func flush() {
        pendingWrite?.cancel()
        writeQueue.sync {
            persistSnapshot()
        }
    }

    private func scheduleWrite() {
        pendingWrite?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.persistSnapshot()
        }
        pendingWrite = work
        writeQueue.asyncAfter(deadline: .now() + debounce, execute: work)
    }

    private func persistSnapshot() {
        stateLock.lock()
        let payload = Payload(version: 1, entries: entries)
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
            NSLog("[HDRViewer] adjustment store write failed: \(error.localizedDescription)")
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let payload = try? JSONDecoder().decode(Payload.self, from: data)
        else { return }

        stateLock.lock()
        entries = payload.entries
        trimLocked()
        stateLock.unlock()
    }

    private func trimLocked() {
        guard entries.count > maxEntries else { return }
        let overflow = entries.count - maxEntries
        let oldest = entries
            .sorted { $0.value.updatedAt < $1.value.updatedAt }
            .prefix(overflow)
        for (key, _) in oldest {
            entries.removeValue(forKey: key)
        }
    }

    private static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("HDRViewer", isDirectory: true)
            .appendingPathComponent("adjustments.json")
    }
}
