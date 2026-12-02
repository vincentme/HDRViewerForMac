import Foundation

/// 网格分组日期的持久化缓存。
///
/// 只保存每张图的最终分组日期（EXIF 拍摄时间 → 修改时间 → 创建时间），
/// key 使用 `ImageIdentity.cacheKey`，文件内容变化后自然失效。数据量很小，
/// 适合跨启动保留，避免重新扫描大型目录的 EXIF。
final class PhotoDateStore {
    static let shared = PhotoDateStore()

    private struct Record: Codable {
        var date: Date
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
        label: "com.yunlu.HDRViewer.photoDates",
        qos: .utility
    )
    private var pendingWrite: DispatchWorkItem?
    private let debounce: TimeInterval
    private let maxEntries = 100_000
    private let trimThreshold = 101_024

    init(
        fileURL: URL = PhotoDateStore.defaultFileURL(),
        debounce: TimeInterval = 0.8
    ) {
        self.fileURL = fileURL
        self.debounce = debounce
        load()
    }

    func date(for key: String) -> Date? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return entries[key]?.date
    }

    func dates(for keys: [String]) -> [String: Date] {
        stateLock.lock()
        defer { stateLock.unlock() }
        var result: [String: Date] = [:]
        for key in keys {
            if let date = entries[key]?.date {
                result[key] = date
            }
        }
        return result
    }

    func set(_ date: Date, for key: String) {
        var changed = false
        stateLock.lock()
        if entries[key]?.date != date {
            entries[key] = Record(date: date, updatedAt: Date())
            trimLocked()
            changed = true
        }
        stateLock.unlock()

        if changed {
            scheduleWrite()
        }
    }

    func flush() {
        writeQueue.sync {
            pendingWrite?.cancel()
            pendingWrite = nil
            persistSnapshot()
        }
    }

    private func scheduleWrite() {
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
            NSLog("[HDRViewer] photo date store write failed: \(error.localizedDescription)")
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
        guard entries.count > trimThreshold else { return }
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
            .appendingPathComponent("photo-dates.json")
    }
}
