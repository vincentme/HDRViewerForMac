import Foundation

enum GridGroupGranularity: Int, CaseIterable {
    case all = 0
    case year = 1
    case month = 2
}

enum GridGroupDateSource: Int, CaseIterable {
    case captureDate = 0
    case modificationDate
    case creationDate

    var title: String {
        switch self {
        case .captureDate: return L10n.t("拍摄时间", "Capture Time")
        case .modificationDate: return L10n.t("修改时间", "Modified")
        case .creationDate: return L10n.t("创建时间", "Created")
        }
    }

    var toolTip: String {
        switch self {
        case .captureDate:
            return L10n.t(
                "拍摄时间缺失时使用文件修改时间",
                "Use file modification time when capture time is missing"
            )
        case .modificationDate:
            return L10n.t("按文件修改时间分组", "Group by file modification time")
        case .creationDate:
            return L10n.t("按文件创建时间分组", "Group by file creation time")
        }
    }
}

struct GridGroup {
    let key: String
    let title: String
    let date: Date?
    let images: [ImageItem]
}

enum GridGrouping {
    static func groups(
        items: [ImageItem],
        groupDates: [String: Date],
        sortDates: [String: Date],
        granularity: GridGroupGranularity,
        sortKey: GridSortKey = .captureDate,
        sortAscending: Bool = false,
        calendar: Calendar = .current
    ) -> [GridGroup] {
        guard granularity != .all else {
            return [GridGroup(
                key: "all",
                title: "",
                date: nil,
                images: GridSorting.sorted(
                    items,
                    dates: sortDates,
                    key: sortKey,
                    ascending: sortAscending
                )
            )]
        }

        // 先按排序键全局排序，再顺序分桶；各桶内部因此天然有序，
        // 不必对每个分组重复排序（调用方已经排过一次时可直接走 sortedItems 入口）。
        let sorted = GridSorting.sorted(
            items,
            dates: sortDates,
            key: sortKey,
            ascending: sortAscending
        )
        return groups(
            sortedItems: sorted,
            groupDates: groupDates,
            granularity: granularity,
            sortAscending: sortAscending,
            calendar: calendar
        )
    }

    /// `sortedItems` 必须已按当前排序键全局有序；分桶保持相对顺序。
    static func groups(
        sortedItems: [ImageItem],
        groupDates: [String: Date],
        granularity: GridGroupGranularity,
        sortAscending: Bool = false,
        calendar: Calendar = .current
    ) -> [GridGroup] {
        guard granularity != .all else {
            return [GridGroup(key: "all", title: "", date: nil, images: sortedItems)]
        }

        // 用引用类型桶；元组值里的数组每 append 一次都会复制整个数组，
        // 八千张同月图片会退化成 O(n²) 的主线程卡顿。
        final class Bucket {
            let title: String
            var date: Date?
            var images: [ImageItem] = []

            init(title: String, date: Date?) {
                self.title = title
                self.date = date
            }
        }

        var buckets: [String: Bucket] = [:]
        for item in sortedItems {
            let date = groupDates[item.cacheKey]
            let key: String
            let components: DateComponents?
            if let date {
                let value = calendar.dateComponents([.year, .month], from: date)
                components = value
                key = granularity == .year
                    ? "y-\(value.year ?? 0)"
                    : "m-\(value.year ?? 0)-\(value.month ?? 0)"
            } else {
                components = nil
                key = "unknown"
            }

            let bucket: Bucket
            if let existing = buckets[key] {
                bucket = existing
            } else {
                let title: String
                if let components {
                    title = granularity == .year
                        ? yearTitle(components.year ?? 0)
                        : monthTitle(
                            year: components.year ?? 0,
                            month: components.month ?? 0
                        )
                } else {
                    title = L10n.t("未知日期", "Unknown Date")
                }
                bucket = Bucket(title: title, date: date)
                buckets[key] = bucket
            }
            bucket.date = bucket.date ?? date
            bucket.images.append(item)
        }

        return buckets
            .map { key, bucket in
                GridGroup(
                    key: key,
                    title: bucket.title,
                    date: bucket.date,
                    images: bucket.images
                )
            }
            .sorted { lhs, rhs in
                switch (lhs.date, rhs.date) {
                case let (left?, right?):
                    if left == right { return lhs.key < rhs.key }
                    return sortAscending ? left < right : left > right
                case (.some, .none):
                    return true
                case (.none, .some):
                    return false
                case (.none, .none):
                    return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
                }
            }
    }

    private static func yearTitle(_ year: Int) -> String {
        L10n.isChinese ? "\(year) 年" : "\(year)"
    }

    private static func monthTitle(year: Int, month: Int) -> String {
        if L10n.isChinese {
            return "\(year) 年 \(month) 月"
        }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = 1
        let date = Calendar.current.date(from: components) ?? Date()
        return monthFormatter.string(from: date)
    }

    /// 每个分组都新建 DateFormatter 很贵；模板固定，复用一个实例。
    private static let monthFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.setLocalizedDateFormatFromTemplate("yMMMM")
        return formatter
    }()
}
