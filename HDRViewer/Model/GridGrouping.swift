import Foundation

enum GridGroupGranularity: Int, CaseIterable {
    case year = 0
    case month = 1
}

struct GridGroup {
    let title: String
    let images: [ImageItem]
}

enum GridGrouping {
    static func groups(
        items: [ImageItem],
        dates: [String: Date],
        granularity: GridGroupGranularity,
        calendar: Calendar = .current
    ) -> [GridGroup] {
        let sorted = items.sorted { lhs, rhs in
            let left = dates[lhs.identity.cacheKey]
            let right = dates[rhs.identity.cacheKey]
            switch (left, right) {
            case let (left?, right?) where left != right:
                return left > right
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            default:
                return ImageItem.isOrderedBefore(lhs, rhs)
            }
        }

        var groups: [GridGroup] = []
        var currentKey: String?
        var currentTitle = ""
        var currentImages: [ImageItem] = []

        func flush() {
            guard !currentImages.isEmpty else { return }
            groups.append(GridGroup(title: currentTitle, images: currentImages))
            currentImages = []
        }

        for item in sorted {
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

            if key != currentKey {
                flush()
                currentKey = key
                currentTitle = title
            }
            currentImages.append(item)
        }
        flush()
        return groups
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
