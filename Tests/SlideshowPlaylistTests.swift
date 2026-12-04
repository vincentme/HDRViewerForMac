import XCTest
@testable import HDRViewer

final class SlideshowPlaylistTests: XCTestCase {
    private func item(_ name: String) -> ImageItem {
        ImageItem(
            url: URL(fileURLWithPath: "/tmp/slideshow/\(name).jpg"),
            displayPath: name,
            modificationDate: nil,
            fileID: nil
        )
    }

    func testSequentialStartsAtCurrentAndWraps() {
        let a = item("a"), b = item("b"), c = item("c")
        var playlist = SlideshowPlaylist(items: [a, b, c], startingAt: b, shuffle: false)

        XCTAssertEqual(playlist.current, b)
        XCTAssertEqual(playlist.positionNumber, 2)
        XCTAssertEqual(playlist.advance(), c)
        XCTAssertEqual(playlist.advance(), a)
        XCTAssertEqual(playlist.rewind(), c)
    }

    func testSequentialWithoutCurrentStartsAtFirst() {
        let a = item("a"), b = item("b")
        var playlist = SlideshowPlaylist(items: [a, b], startingAt: nil, shuffle: false)

        XCTAssertEqual(playlist.current, a)
        XCTAssertEqual(playlist.advance(), b)
        XCTAssertEqual(playlist.positionNumber, 2)
    }

    func testShuffleStartsWithCurrentAndContainsEveryItemOnce() {
        let items = (0..<8).map { item("\($0)") }
        let current = items[3]
        var playlist = SlideshowPlaylist(items: items, startingAt: current, shuffle: true)

        XCTAssertEqual(playlist.current, current)
        XCTAssertEqual(playlist.order.count, items.count)
        XCTAssertEqual(Set(playlist.order), Set(items.indices))

        var seen = Set<String>()
        for _ in 0..<items.count {
            seen.insert(playlist.current!.displayPath)
            playlist.advance()
        }
        XCTAssertEqual(seen, Set(items.map(\.displayPath)))
        XCTAssertEqual(playlist.order.count, items.count)
        XCTAssertEqual(Set(playlist.order), Set(items.indices))
    }

    func testSeekMovesWithinCurrentOrder() {
        let a = item("a"), b = item("b"), c = item("c")
        var playlist = SlideshowPlaylist(items: [a, b, c], startingAt: a, shuffle: false)

        XCTAssertTrue(playlist.seek(to: c))
        XCTAssertEqual(playlist.current, c)
        XCTAssertFalse(playlist.seek(to: item("missing")))
    }

    func testPeekAndUpcomingMatchFollowingAdvances() {
        let items = (0..<5).map { item("\($0)") }
        var playlist = SlideshowPlaylist(items: items, startingAt: items[3], shuffle: true)

        let upcoming = playlist.upcoming(limit: 4)
        XCTAssertEqual(upcoming.count, 4)
        XCTAssertEqual(playlist.current, items[3], "peek / upcoming 不能改变当前项")
        XCTAssertEqual(playlist.peekNext(), upcoming.first)

        var advanced: [ImageItem] = []
        for _ in 0..<upcoming.count {
            advanced.append(playlist.advance()!)
        }
        XCTAssertEqual(advanced, upcoming)
    }

    func testShuffleOrderIsStableAcrossLoop() {
        let items = (0..<6).map { item("\($0)") }
        var playlist = SlideshowPlaylist(items: items, startingAt: nil, shuffle: true)
        let order = playlist.order

        for _ in 0..<(items.count * 2) {
            playlist.advance()
        }
        XCTAssertEqual(playlist.order, order, "随机顺序在本次播放内保持稳定，保证预取命中")
    }

    func testEmptyPlaylistHasNoCurrent() {
        var playlist = SlideshowPlaylist(items: [], startingAt: nil, shuffle: true)
        XCTAssertNil(playlist.current)
        XCTAssertNil(playlist.advance())
        XCTAssertNil(playlist.rewind())
    }
}

final class SlideshowPreferencesTests: XCTestCase {
    func testDefaultsAndClamping() {
        let defaults = UserDefaults.standard
        let keys = [
            "HDRViewer.SlideshowInterval",
            "HDRViewer.SlideshowShuffle",
            "HDRViewer.SlideshowIncludeSubfolders",
            "HDRViewer.SlideshowTransition",
            "HDRViewer.SlideshowImmersive"
        ]
        let saved = keys.map { ($0, defaults.object(forKey: $0)) }
        defer {
            for (key, value) in saved {
                if let value {
                    defaults.set(value, forKey: key)
                } else {
                    defaults.removeObject(forKey: key)
                }
            }
        }

        for key in keys { defaults.removeObject(forKey: key) }
        XCTAssertEqual(SlideshowPreferences.interval, 10)
        XCTAssertFalse(SlideshowPreferences.shuffle)
        XCTAssertFalse(SlideshowPreferences.includeSubfolders)
        XCTAssertEqual(SlideshowPreferences.transition, .fade)
        XCTAssertFalse(SlideshowPreferences.immersive)

        SlideshowPreferences.interval = 2
        XCTAssertEqual(SlideshowPreferences.interval, 2)
        SlideshowPreferences.interval = 500
        XCTAssertEqual(SlideshowPreferences.interval, 120)
        SlideshowPreferences.transition = .zoom
        XCTAssertEqual(SlideshowPreferences.transition, .zoom)
        SlideshowPreferences.immersive = true
        XCTAssertTrue(SlideshowPreferences.immersive)
    }
}
