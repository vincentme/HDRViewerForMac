import Foundation

enum GridSortKey: Int, CaseIterable {
    case name = 0
    case captureDate = 1
    case creationDate = 2
    case modificationDate = 3
    case fileSize = 4

    var title: String {
        switch self {
        case .name: return L10n.t("文件名", "File Name")
        case .captureDate: return L10n.t("拍摄日期", "Capture Date")
        case .creationDate: return L10n.t("创建日期", "Creation Date")
        case .modificationDate: return L10n.t("修改日期", "Modification Date")
        case .fileSize: return L10n.t("文件大小", "File Size")
        }
    }

    /// 按文件时间排序时，分组自动跟随排序所用的时间，无需单独选择。
    var groupingDateSource: GridGroupDateSource? {
        switch self {
        case .captureDate: return .captureDate
        case .creationDate: return .creationDate
        case .modificationDate: return .modificationDate
        case .name, .fileSize: return nil
        }
    }
}

enum GridSorting {
    static func sorted(
        _ items: [ImageItem],
        dates: [String: Date],
        key: GridSortKey,
        ascending: Bool
    ) -> [ImageItem] {
        // 拍摄日期排序会把 ImageIdentity.cacheKey 的计算放进比较器，
        // 每次比较都重新拼文件 ID 字符串；先算好每条记录的日期。
        if key == .captureDate {
            let entries = items.map { item in
                (
                    item: item,
                    date: dates[item.cacheKey] ?? item.modificationDate
                )
            }
            return entries.sorted { lhs, rhs in
                let comparison = compareOptionalDate(lhs.date, rhs.date)
                if comparison == 0 {
                    return ImageItem.isOrderedBefore(lhs.item, rhs.item)
                }
                return ascending ? comparison < 0 : comparison > 0
            }.map(\.item)
        }

        return items.sorted { lhs, rhs in
            let comparison = compare(lhs, rhs, dates: dates, key: key)
            if comparison == 0 {
                return ImageItem.isOrderedBefore(lhs, rhs)
            }
            return ascending ? comparison < 0 : comparison > 0
        }
    }

    private static func compare(
        _ lhs: ImageItem,
        _ rhs: ImageItem,
        dates: [String: Date],
        key: GridSortKey
    ) -> Int {
        switch key {
        case .name:
            return compareText(lhs.displayPath, rhs.displayPath)
        case .captureDate:
            return compareOptionalDate(
                captureDate(lhs, dates: dates),
                captureDate(rhs, dates: dates)
            )
        case .creationDate:
            return compareOptionalDate(lhs.creationDate, rhs.creationDate)
        case .modificationDate:
            return compareOptionalDate(lhs.modificationDate, rhs.modificationDate)
        case .fileSize:
            if lhs.fileSize == rhs.fileSize { return 0 }
            return lhs.fileSize < rhs.fileSize ? -1 : 1
        }
    }

    /// 不可解析的日期始终排在最后，无论升序还是降序。
    private static func compareOptionalDate(_ lhs: Date?, _ rhs: Date?) -> Int {
        switch (lhs, rhs) {
        case let (lhs?, rhs?):
            if lhs == rhs { return 0 }
            return lhs < rhs ? -1 : 1
        case (.some, .none):
            return -1
        case (.none, .some):
            return 1
        case (.none, .none):
            return 0
        }
    }

    /// 日期解析结果包含拍摄日期和文件时间回退；未解析时先用修改时间占位。
    private static func captureDate(_ item: ImageItem, dates: [String: Date]) -> Date? {
        dates[item.cacheKey] ?? item.modificationDate
    }

    private static func compareText(_ lhs: String, _ rhs: String) -> Int {
        switch lhs.localizedStandardCompare(rhs) {
        case .orderedAscending: return -1
        case .orderedDescending: return 1
        case .orderedSame: return 0
        }
    }
}
