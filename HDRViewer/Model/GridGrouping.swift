import Foundation

enum GridGroupGranularity: Int, CaseIterable {
    case all = 0
    case year = 1
    case month = 2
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
        dates: [String: Date],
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
                    dates: dates,
                    key: sortKey,
                    ascending: sortAscending
                )
            )]
        }

        var buckets: [String: (title: String, date: Date?, images: [ImageItem])] = [:]
        for item in items {
            let date = dates[item.identity.cacheKey]
            let key: String
            let title: String
            if let date {
                let components = calendar.dateComponents([.year, .month], from: date)
                if granularity == .year {
                    key = "y-\(components.year ?? 0)"
                    title = yearTitle(components.year ?? 0)
                } else {
                    key = "m-\(components.year ?? 0)-\(components.month ?? 0)"
                    title = monthTitle(
                        year: components.year ?? 0,
                        month: components.month ?? 0
                    )
                }
            } else {
                key = "unknown"
                title = L10n.t("未知日期", "Unknown Date")
            }
            var bucket = buckets[key] ?? (title: title, date: date, images: [])
            bucket.date = bucket.date ?? date
            bucket.images.append(item)
            buckets[key] = bucket
        }

        return buckets
            .map { key, bucket in
                GridGroup(
                    key: key,
                    title: bucket.title,
                    date: bucket.date,
                    images: GridSorting.sorted(
                        bucket.images,
                        dates: dates,
                        key: sortKey,
                        ascending: sortAscending
                    )
                )
            }
            .sorted { lhs, rhs in
                switch (lhs.date, rhs.date) {
                case let (left?, right?):
                    return left > right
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
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.setLocalizedDateFormatFromTemplate("yMMMM")
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = 1
        let date = Calendar.current.date(from: components) ?? Date()
        return formatter.string(from: date)
    }
}
