import Foundation

final class RecentFoldersStore {
    static let shared = RecentFoldersStore()

    private let defaultsKey = "HDRViewer.recentFolders"
    private let maxCount = 10
    private let defaults = UserDefaults.standard

    private(set) var urls: [URL] = []

    init() {
        load()
    }

    func add(_ url: URL) {
        let standardized = url.standardizedFileURL
        var paths = urls.map(\.path).filter { $0 != standardized.path }
        paths.insert(standardized.path, at: 0)
        paths = Array(paths.prefix(maxCount))
        defaults.set(paths, forKey: defaultsKey)
        urls = paths.map { URL(fileURLWithPath: $0) }
    }

    func remove(_ url: URL) {
        let path = url.standardizedFileURL.path
        let paths = urls.map(\.path).filter { $0 != path }
        defaults.set(paths, forKey: defaultsKey)
        urls = paths.map { URL(fileURLWithPath: $0) }
    }

    private func load() {
        let paths = defaults.stringArray(forKey: defaultsKey) ?? []
        urls = paths
            .filter { FileManager.default.fileExists(atPath: $0, isDirectory: nil) }
            .prefix(maxCount)
            .map { URL(fileURLWithPath: $0) }
    }
}
