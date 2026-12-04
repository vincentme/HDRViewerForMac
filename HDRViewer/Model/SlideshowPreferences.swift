import Foundation

enum SlideshowTransition: Int, CaseIterable {
    case none = 0
    case fade
    case slide
    case zoom

    var title: String {
        switch self {
        case .none: return L10n.t("无", "None")
        case .fade: return L10n.t("淡入淡出", "Crossfade")
        case .slide: return L10n.t("滑动", "Slide")
        case .zoom: return L10n.t("缩放", "Zoom")
        }
    }

    var duration: TimeInterval {
        switch self {
        case .none: return 0
        case .fade, .zoom: return 0.55
        case .slide: return 0.5
        }
    }
}

enum SlideshowPreferences {
    static let defaultInterval: TimeInterval = 10
    static let intervalOptions: [TimeInterval] = [3, 5, 10, 15, 30]

    private static let intervalKey = "HDRViewer.SlideshowInterval"
    private static let shuffleKey = "HDRViewer.SlideshowShuffle"
    private static let subfoldersKey = "HDRViewer.SlideshowIncludeSubfolders"
    private static let transitionKey = "HDRViewer.SlideshowTransition"
    private static let immersiveKey = "HDRViewer.SlideshowImmersive"

    private static var defaults: UserDefaults { .standard }

    static var interval: TimeInterval {
        get {
            guard defaults.object(forKey: intervalKey) != nil else {
                return defaultInterval
            }
            let value = defaults.double(forKey: intervalKey)
            return value > 0 ? value : defaultInterval
        }
        set {
            defaults.set(min(max(newValue, 1), 120), forKey: intervalKey)
        }
    }

    static var shuffle: Bool {
        get {
            guard defaults.object(forKey: shuffleKey) != nil else { return false }
            return defaults.bool(forKey: shuffleKey)
        }
        set { defaults.set(newValue, forKey: shuffleKey) }
    }

    static var includeSubfolders: Bool {
        get {
            guard defaults.object(forKey: subfoldersKey) != nil else { return false }
            return defaults.bool(forKey: subfoldersKey)
        }
        set { defaults.set(newValue, forKey: subfoldersKey) }
    }

    static var transition: SlideshowTransition {
        get {
            guard defaults.object(forKey: transitionKey) != nil else { return .fade }
            return SlideshowTransition(rawValue: defaults.integer(forKey: transitionKey)) ?? .fade
        }
        set { defaults.set(newValue.rawValue, forKey: transitionKey) }
    }

    static var immersive: Bool {
        get {
            guard defaults.object(forKey: immersiveKey) != nil else { return false }
            return defaults.bool(forKey: immersiveKey)
        }
        set { defaults.set(newValue, forKey: immersiveKey) }
    }
}
