import XCTest

final class GridGroupingTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func item(_ name: String, id: UInt8, size: Int64 = 0) -> ImageItem {
        ImageItem(
            url: URL(fileURLWithPath: "/tmp/\(name)"),
            displayPath: name,
            modificationDate: nil,
            fileID: Data([id]),
            fileSize: size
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

    func testSortingByNameAndSize() {
        let a = item("a.jpg", id: 1, size: 10)
        let b = item("b.jpg", id: 2, size: 30)
        let c = item("c.jpg", id: 3, size: 20)

        XCTAssertEqual(
            GridSorting.sorted([c, b, a], dates: [:], key: .name, ascending: true)
                .map(\.displayPath),
            ["a.jpg", "b.jpg", "c.jpg"]
        )
        XCTAssertEqual(
            GridSorting.sorted([a, c, b], dates: [:], key: .fileSize, ascending: false)
                .map(\.displayPath),
            ["b.jpg", "c.jpg", "a.jpg"]
        )
    }

    func testDateSortKeysDriveGroupingDateSource() {
        XCTAssertEqual(GridSortKey.captureDate.groupingDateSource, .captureDate)
        XCTAssertEqual(GridSortKey.creationDate.groupingDateSource, .creationDate)
        XCTAssertEqual(GridSortKey.modificationDate.groupingDateSource, .modificationDate)
        XCTAssertNil(GridSortKey.name.groupingDateSource)
        XCTAssertNil(GridSortKey.fileSize.groupingDateSource)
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
            groupDates: dates,
            sortDates: dates,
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
            groupDates: dates,
            sortDates: dates,
            granularity: .year,
            calendar: calendar
        )
        XCTAssertEqual(years.count, 3)
        XCTAssertEqual(years[0].images, [july, january])
        XCTAssertEqual(years[1].images, [old])
        XCTAssertEqual(years[2].images, [unknown])
    }

    func testMonthAndYearGroupingFollowAscendingDirection() {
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
            groupDates: dates,
            sortDates: dates,
            granularity: .month,
            sortAscending: true,
            calendar: calendar
        )
        XCTAssertEqual(months.map(\.images), [[old], [january], [july], [unknown]])

        let years = GridGrouping.groups(
            items: [old, july, unknown, january],
            groupDates: dates,
            sortDates: dates,
            granularity: .year,
            sortAscending: true,
            calendar: calendar
        )
        XCTAssertEqual(years.map(\.images), [[old], [january, july], [unknown]])
    }

    func testGroupDatesAreIndependentFromSortDates() {
        let january = item("january.jpg", id: 1)
        let july = item("july.jpg", id: 2)
        let december = item("december.jpg", id: 3)

        let groupDates = [
            january.identity.cacheKey: date(2024, 12),
            july.identity.cacheKey: date(2024, 7),
            december.identity.cacheKey: date(2024, 7)
        ]
        let sortDates = [
            january.identity.cacheKey: date(2023, 1),
            july.identity.cacheKey: date(2024, 7),
            december.identity.cacheKey: date(2023, 12)
        ]

        let groups = GridGrouping.groups(
            items: [january, july, december],
            groupDates: groupDates,
            sortDates: sortDates,
            granularity: .month,
            sortKey: .captureDate,
            sortAscending: true,
            calendar: calendar
        )

        XCTAssertEqual(groups.map(\.images), [[december, july], [january]])
    }
}
