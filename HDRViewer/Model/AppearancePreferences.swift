import AppKit

/// 应用外观：跟随系统 / 浅色 / 深色。
enum AppearancePreferences {
    enum Mode: Int {
        case system = 0
        case light = 1
        case dark = 2

        var title: String {
            switch self {
            case .system: return L10n.t("跟随系统", "System")
            case .light: return L10n.t("浅色", "Light")
            case .dark: return L10n.t("深色", "Dark")
            }
        }

        var appearance: NSAppearance? {
            switch self {
            case .system: return nil
            case .light: return NSAppearance(named: .aqua)
            case .dark: return NSAppearance(named: .darkAqua)
            }
        }
    }

    private static let key = "HDRViewer.appearance"

    static var mode: Mode {
        get { Mode(rawValue: UserDefaults.standard.integer(forKey: key)) ?? .system }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }

    static func apply(_ mode: Mode = AppearancePreferences.mode) {
        let appearance = mode.appearance
        NSApp.appearance = appearance
        for window in NSApp.windows {
            window.appearance = appearance
        }
    }
}
