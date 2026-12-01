import Foundation

/// 高内存占用的预取策略。所有开关默认开启，用户可以主动关闭。
enum PrefetchPreferences {
    private static let imagePrefetchKey = "HDRViewer.PrefetchImages"
    private static let sdrToHDRPrefetchKey = "HDRViewer.PrefetchSDRToHDR"
    private static let automaticPressureKey = "HDRViewer.PrefetchAutoPauseOnMemoryPressure"

    static var imagePrefetchEnabled: Bool {
        get {
            guard defaults.object(forKey: imagePrefetchKey) != nil else { return true }
            return defaults.bool(forKey: imagePrefetchKey)
        }
        set { defaults.set(newValue, forKey: imagePrefetchKey) }
    }

    static var sdrToHDRPrefetchEnabled: Bool {
        get {
            guard defaults.object(forKey: sdrToHDRPrefetchKey) != nil else { return true }
            return defaults.bool(forKey: sdrToHDRPrefetchKey)
        }
        set { defaults.set(newValue, forKey: sdrToHDRPrefetchKey) }
    }

    static var autoPauseOnMemoryPressure: Bool {
        get {
            guard defaults.object(forKey: automaticPressureKey) != nil else { return true }
            return defaults.bool(forKey: automaticPressureKey)
        }
        set { defaults.set(newValue, forKey: automaticPressureKey) }
    }

    private static var defaults: UserDefaults { .standard }
}
