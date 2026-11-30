import XCTest

final class ViewPreferencesTests: XCTestCase {
    private let viewModeKey = "HDRViewer.ViewMode"
    private var originalValue: Any?

    override func setUp() {
        super.setUp()
        originalValue = UserDefaults.standard.object(forKey: viewModeKey)
    }

    override func tearDown() {
        if let originalValue {
            UserDefaults.standard.set(originalValue, forKey: viewModeKey)
        } else {
            UserDefaults.standard.removeObject(forKey: viewModeKey)
        }
        super.tearDown()
    }

    func testMissingKeyDefaultsToLoupe() {
        UserDefaults.standard.removeObject(forKey: viewModeKey)
        XCTAssertEqual(ViewPreferences.viewMode, .loupe)
    }

    func testViewModePersists() {
        ViewPreferences.viewMode = .grid
        XCTAssertEqual(ViewPreferences.viewMode, .grid)
        XCTAssertEqual(
            UserDefaults.standard.integer(forKey: viewModeKey),
            ViewPreferences.ViewMode.grid.rawValue
        )

        ViewPreferences.viewMode = .loupe
        XCTAssertEqual(ViewPreferences.viewMode, .loupe)
    }

    func testInvalidRawValueFallsBackToLoupe() {
        UserDefaults.standard.set(99, forKey: viewModeKey)
        XCTAssertEqual(ViewPreferences.viewMode, .loupe)
    }
}
