import Foundation
import ImageIO

/// 从 ImageIO 属性字典里整理出的拍摄参数，供信息面板展示。
///
/// 只保留肉眼可读且常用的字段；缺失的字段为 nil，渲染时不占行。
struct ExifSummary: Equatable {
    var camera: String?
    var lens: String?
    var aperture: String?
    var shutter: String?
    var iso: String?
    var focalLength: String?
    var capturedAt: String?

    /// 至少有一个字段有值才值得在面板里占一组。
    var isEmpty: Bool {
        camera == nil && lens == nil && aperture == nil && shutter == nil
            && iso == nil && focalLength == nil && capturedAt == nil
    }

    /// ImageIO 的 `CGImageSourceCopyPropertiesAtIndex` 结果。
    static func parse(_ properties: [CFString: Any]?) -> ExifSummary? {
        guard let properties else { return nil }

        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let aux = properties[kCGImagePropertyExifAuxDictionary] as? [CFString: Any]

        let summary = ExifSummary(
            camera: parseCamera(tiff),
            lens: parseLens(exif, aux: aux),
            aperture: parseAperture(exif),
            shutter: parseShutter(exif),
            iso: parseISO(exif),
            focalLength: parseFocalLength(exif),
            capturedAt: parseDate(
                exif?[kCGImagePropertyExifDateTimeOriginal]
                    ?? tiff?[kCGImagePropertyTIFFDateTime]
            )
        )

        return summary.isEmpty ? nil : summary
    }

    // MARK: - 各字段

    private static func parseCamera(_ tiff: [CFString: Any]?) -> String? {
        guard let tiff else { return nil }
        let make = string(tiff[kCGImagePropertyTIFFMake])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let model = string(tiff[kCGImagePropertyTIFFModel])?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        switch (make, model) {
        case let (make?, model?) where !make.isEmpty && !model.isEmpty:
            // 有些相机把品牌写进了型号，避免 "Canon · Canon EOS R5"。
            if model.hasPrefix(make) { return model }
            return "\(make) \(model)"
        case let (make?, _) where !make.isEmpty:
            return make
        case let (_, model?) where !model.isEmpty:
            return model
        default:
            return nil
        }
    }

    private static func parseLens(_ exif: [CFString: Any]?, aux: [CFString: Any]?) -> String? {
        let candidates = [
            exif?[kCGImagePropertyExifLensModel],
            aux?[kCGImagePropertyExifAuxLensID],
            exif?[kCGImagePropertyExifLensMake]
        ]
        for candidate in candidates {
            if let value = string(candidate)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty {
                return value
            }
        }
        return nil
    }

    private static func parseAperture(_ exif: [CFString: Any]?) -> String? {
        guard let value = number(exif?[kCGImagePropertyExifFNumber]), value > 0 else { return nil }
        return "f/\(formatNumber(value, digits: 1))"
    }

    private static func parseShutter(_ exif: [CFString: Any]?) -> String? {
        guard let seconds = number(exif?[kCGImagePropertyExifExposureTime]), seconds > 0 else {
            return nil
        }
        if seconds >= 1 {
            return "\(formatNumber(seconds, digits: 1)) s"
        }
        let denominator = Int((1.0 / seconds).rounded())
        guard denominator > 0 else { return nil }
        return "1/\(denominator) s"
    }

    private static func parseISO(_ exif: [CFString: Any]?) -> String? {
        if let array = exif?[kCGImagePropertyExifISOSpeedRatings] as? [Any],
           let first = array.first,
           let value = number(first), value > 0 {
            return String(Int(value.rounded()))
        }
        guard let value = number(exif?[kCGImagePropertyExifISOSpeedRatings]), value > 0 else {
            return nil
        }
        return String(Int(value.rounded()))
    }

    private static func parseFocalLength(_ exif: [CFString: Any]?) -> String? {
        guard let value = number(exif?[kCGImagePropertyExifFocalLength]), value > 0 else {
            return nil
        }
        let base = "\(formatNumber(value, digits: 1)) mm"
        guard let equivalent = number(exif?[kCGImagePropertyExifFocalLenIn35mmFilm]),
              equivalent > 0, abs(equivalent - value) > 0.5
        else { return base }
        return base + L10n.equivalentFocal(formatNumber(equivalent, digits: 0))
    }

    /// EXIF 时间是 `yyyy:MM:dd HH:mm:ss`，换成更常见的 `yyyy-MM-dd HH:mm:ss`。
    private static func parseDate(_ raw: Any?) -> String? {
        guard let value = string(raw) else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 19 else { return nil }
        let datePart = trimmed.prefix(10).replacingOccurrences(of: ":", with: "-")
        let timePart = trimmed.dropFirst(11).prefix(8)
        return "\(datePart) \(timePart)"
    }

    // MARK: - 基础类型

    private static func string(_ value: Any?) -> String? {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    private static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let double = value as? Double { return double }
        if let int = value as? Int { return Double(int) }
        return nil
    }

    private static func formatNumber(_ value: Double, digits: Int) -> String {
        if abs(value - value.rounded()) < 0.001 {
            return String(Int(value.rounded()))
        }
        return String(format: "%.\(digits)f", value)
    }
}
