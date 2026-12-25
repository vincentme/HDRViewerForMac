import Foundation

/// App 内的轻量双语层：只跟随系统全局首选语言。
///
/// 首选语言是中文时显示中文，其余一律回退英文；这样法语、日语等
/// 未支持语言不会停在中文，而是落到英文。
enum L10n {
    enum Language {
        case chinese
        case english
    }

    static let language: Language = {
        let primary = Locale.preferredLanguages.first?.lowercased() ?? "en"
        return primary.hasPrefix("zh") ? .chinese : .english
    }()

    static var isChinese: Bool { language == .chinese }

    static func t(_ chinese: String, _ english: String) -> String {
        isChinese ? chinese : english
    }

    static func photos(_ count: Int) -> String {
        isChinese ? "\(count) 张" : "\(count) image\(count == 1 ? "" : "s")"
    }

    /// 当前图片位置：第几张 / 总张数。
    static func photoPosition(_ index: Int, total: Int) -> String {
        isChinese
            ? "第 \(index)/\(total) 张"
            : "\(index) of \(total) image\(total == 1 ? "" : "s")"
    }

    static func skipped(_ count: Int) -> String {
        isChinese ? "，跳过 \(count) 项" : ", \(count) skipped"
    }

    static func frameSummary(count: Int, fps: Double) -> String {
        isChinese
            ? String(format: "%d 帧 · %.1f fps", count, fps)
            : String(format: "%d frames · %.1f fps", count, fps)
    }

    static func framePosition(index: Int, count: Int) -> String {
        isChinese ? "第 \(index)/\(count) 帧 · " : "Frame \(index)/\(count) · "
    }

    static func proxy(width: Int, height: Int, factor: Int) -> String {
        isChinese
            ? "1/\(factor)（\(width) × \(height)）"
            : "1/\(factor) (\(width) × \(height))"
    }

    static func equivalentFocal(_ value: String) -> String {
        isChinese ? "（等效 \(value) mm）" : " (equivalent \(value) mm)"
    }

    static func decoding(_ fileName: String) -> String {
        isChinese ? "正在解码 \(fileName)…" : "Decoding \(fileName)…"
    }
}
