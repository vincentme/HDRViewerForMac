import XCTest

final class GridGroupingTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func item(_ name: String, id: UInt8) -> ImageItem {
        ImageItem(
            url: URL(fileURLWithPath: "/tmp/\(name)"),
            displayPath: name,
            modificationDate: nil,
            fileID: Data([id])
        )
    }

    private func date(_ year: Int, _ month: Int, _ day: Int = 1) -> Date {
        calendar.date(from: DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: year,
            month: month,
            day: day
        ))!
    }

    func testExifDateParsing() {
        let date = PhotoDateResolver.parseExifDate("2024:07:01 12:34:56")
        XCTAssertNotNil(date)
        let components = Calendar.current.dateComponents([.year, .month, .day], from: date!)
        XCTAssertEqual(components.year, 2024)
        XCTAssertEqual(components.month, 7)
        XCTAssertEqual(components.day, 1)
    }

    func testMonthAndYearGroupingAreNewestFirst() {
        let july = item("july.jpg", id: 1)
        let january = item("january.jpg", id: 2)
        let old = item("old.jpg", id: 3)
        let unknown = item("unknown.jpg", id: 4)
        let dates = [
            july.identity.cacheKey: date(2024, 7),
            january.identity.cacheKey: date(2024, 1),
            old.identity.cacheKey: date(2023, 12)
        ]

        let months = GridGrouping.groups(
            items: [old, july, unknown, january],
            dates: dates,
            granularity: .month,
            calendar: calendar
        )
        XCTAssertEqual(months.count, 4)
        XCTAssertEqual(months[0].images, [july])
        XCTAssertEqual(months[1].images, [january])
        XCTAssertEqual(months[2].images, [old])
        XCTAssertEqual(months[3].images, [unknown])

        let years = GridGrouping.groups(
            items: [old, july, unknown, january],
            dates: dates,
            granularity: .year,
            calendar: calendar
        )
        XCTAssertEqual(years.count, 3)
        XCTAssertEqual(years[0].images, [july, january])
        XCTAssertEqual(years[1].images, [old])
        XCTAssertEqual(years[2].images, [unknown])
    }
}
