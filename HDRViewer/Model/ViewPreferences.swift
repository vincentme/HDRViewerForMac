import AppKit

/// 「查看」菜单里的显示偏好，集中持久化，视图层读取。
enum ViewPreferences {
    enum ZoomMode: Int {
        case fit = 0       // 适应窗口
        case actual = 1    // 实际像素 1:1
        case fill = 2      // 填充窗口（裁切）
    }

    enum Background: Int {
        case white = 0
        case gray = 1
        case black = 2
        case custom = 3
        /// 跟随应用主题：深色炭灰 / 浅色暖灰。
        case adaptive = 4
    }

    enum ThumbnailSize: Int {
        case small = 0
        case medium = 1
        case large = 2

        var side: CGFloat {
            switch self {
            case .small: return 44
            case .medium: return 72
            case .large: return 112
            }
        }
    }

    enum HistogramMode: Int {
        case luminance = 0
        case rgb = 1
    }

    /// 中间画布的浏览模式：网格总览 / 单张预览。
    enum ViewMode: Int {
        case grid = 0
        case loupe = 1
    }

    private static let zoomKey = "HDRViewer.ZoomMode"
    private static let backgroundKey = "HDRViewer.Background"
    private static let thumbnailKey = "HDRViewer.ThumbnailSize"
    private static let customColorKey = "HDRViewer.CustomBackground"
    private static let histogramModeKey = "HDRViewer.HistogramMode"
    private static let gridGranularityKey = "HDRViewer.GridGranularity"
    private static let gridGroupDateSourceKey = "HDRViewer.GridGroupDateSource"
    private static let gridSortKey = "HDRViewer.GridSortKey"
    private static let gridSortAscendingKey = "HDRViewer.GridSortAscending"
    private static let viewModeKey = "HDRViewer.ViewMode"
    private static let sdrToHDREnabledKey = "HDRViewer.SDRToHDREnabled"
    private static let sdrToHDRStrengthKey = "HDRViewer.SDRToHDRStrength"
    private static let rawExtendedDynamicRangeKey = "HDRViewer.RawExtendedDynamicRange"

    static var zoomMode: ZoomMode {
        get { ZoomMode(rawValue: defaults.integer(forKey: zoomKey)) ?? .fit }
        set { defaults.set(newValue.rawValue, forKey: zoomKey) }
    }

    static var background: Background {
        get {
            // integer(forKey:) 对缺失键返回 0，会误判成白色；先判断键是否存在。
            guard defaults.object(forKey: backgroundKey) != nil else { return .adaptive }
            return Background(rawValue: defaults.integer(forKey: backgroundKey)) ?? .adaptive
        }
        set { defaults.set(newValue.rawValue, forKey: backgroundKey) }
    }

    static var customColor: NSColor {
        get {
            if let data = defaults.data(forKey: customColorKey),
               let color = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data) {
                return color
            }
            return .systemGray
        }
        set {
            if let data = try? NSKeyedArchiver.archivedData(
                withRootObject: newValue, requiringSecureCoding: false) {
                defaults.set(data, forKey: customColorKey)
            }
        }
    }

    static var thumbnailSize: ThumbnailSize {
        get { ThumbnailSize(rawValue: defaults.integer(forKey: thumbnailKey)) ?? .medium }
        set { defaults.set(newValue.rawValue, forKey: thumbnailKey) }
    }

    static var histogramMode: HistogramMode {
        get { HistogramMode(rawValue: defaults.integer(forKey: histogramModeKey)) ?? .luminance }
        set { defaults.set(newValue.rawValue, forKey: histogramModeKey) }
    }

    static var viewMode: ViewMode {
        get {
            // 缺失时 integer(forKey:) 返回 0，会误判成网格；默认应是单张。
            guard defaults.object(forKey: viewModeKey) != nil else { return .loupe }
            return ViewMode(rawValue: defaults.integer(forKey: viewModeKey)) ?? .loupe
        }
        set { defaults.set(newValue.rawValue, forKey: viewModeKey) }
    }

    /// 网格默认平铺，避免每次打开网格都读取全目录 EXIF；分组是显式模式。
    static var gridGranularity: GridGroupGranularity {
        get {
            guard defaults.object(forKey: gridGranularityKey) != nil else { return .all }
            return GridGroupGranularity(rawValue: defaults.integer(forKey: gridGranularityKey)) ?? .all
        }
        set { defaults.set(newValue.rawValue, forKey: gridGranularityKey) }
    }

    /// 年 / 月分组使用的时间；与排序键独立，便于按文件名排序时仍按明确的时间分组。
    static var gridGroupDateSource: GridGroupDateSource {
        get {
            guard defaults.object(forKey: gridGroupDateSourceKey) != nil else {
                return .captureDate
            }
            return GridGroupDateSource(
                rawValue: defaults.integer(forKey: gridGroupDateSourceKey)
            ) ?? .captureDate
        }
        set { defaults.set(newValue.rawValue, forKey: gridGroupDateSourceKey) }
    }

    static var gridSort: GridSortKey {
        get {
            guard defaults.object(forKey: gridSortKey) != nil else { return .name }
            return GridSortKey(rawValue: defaults.integer(forKey: gridSortKey)) ?? .name
        }
        set { defaults.set(newValue.rawValue, forKey: gridSortKey) }
    }

    static var gridSortAscending: Bool {
        get {
            guard defaults.object(forKey: gridSortAscendingKey) != nil else { return true }
            return defaults.bool(forKey: gridSortAscendingKey)
        }
        set { defaults.set(newValue, forKey: gridSortAscendingKey) }
    }

    /// SDR→HDR 是全局开关，默认关闭，但一旦切换就跨启动保持。
    static var sdrToHDREnabled: Bool {
        get {
            guard defaults.object(forKey: sdrToHDREnabledKey) != nil else { return false }
            return defaults.bool(forKey: sdrToHDREnabledKey)
        }
        set { defaults.set(newValue, forKey: sdrToHDREnabledKey) }
    }

    /// GMNet 强度：11 档（0%、10%…100%），默认 50%；0 严格回退 SDR。
    static var sdrToHDRStrength: Float {
        get {
            guard defaults.object(forKey: sdrToHDRStrengthKey) != nil else { return 0.5 }
            return quantizedSDRToHDRStrength(defaults.float(forKey: sdrToHDRStrengthKey))
        }
        set { defaults.set(quantizedSDRToHDRStrength(newValue), forKey: sdrToHDRStrengthKey) }
    }

    static func quantizedSDRToHDRStrength(_ value: Float) -> Float {
        min(max((value * 10).rounded() / 10, 0), 1)
    }

    /// `CIRAWFilter.extendedDynamicRangeAmount`：0 关闭 EDR，1 为系统默认，2 为最大 EDR。
    /// 这是真正改变 RAW 高光范围的参数，改动后必须重新解码。
    static var rawExtendedDynamicRangeAmount: Float {
        get {
            guard defaults.object(forKey: rawExtendedDynamicRangeKey) != nil else {
                return RawImageDecoder.defaultExtendedDynamicRangeAmount
            }
            return clampedRawExtendedDynamicRange(defaults.float(forKey: rawExtendedDynamicRangeKey))
        }
        set { defaults.set(clampedRawExtendedDynamicRange(newValue), forKey: rawExtendedDynamicRangeKey) }
    }

    static func clampedRawExtendedDynamicRange(_ value: Float) -> Float {
        guard value.isFinite else { return RawImageDecoder.defaultExtendedDynamicRangeAmount }
        return min(max((value * 10).rounded() / 10, 0), 2)
    }

    private static var defaults: UserDefaults { .standard }
}
