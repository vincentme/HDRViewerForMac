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

    func testGridGroupDateSourceDefaultsAndPersists() {
        let key = "HDRViewer.GridGroupDateSource"
        let oldValue = UserDefaults.standard.object(forKey: key)
        defer {
            if let oldValue {
                UserDefaults.standard.set(oldValue, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        UserDefaults.standard.removeObject(forKey: key)
        XCTAssertEqual(ViewPreferences.gridGroupDateSource, .captureDate)

        ViewPreferences.gridGroupDateSource = .modificationDate
        XCTAssertEqual(ViewPreferences.gridGroupDateSource, .modificationDate)
        XCTAssertEqual(UserDefaults.standard.integer(forKey: key), 1)
    }

    func testSDRToHDRDefaultsAndQuantization() {
        let enabledKey = "HDRViewer.SDRToHDREnabled"
        let strengthKey = "HDRViewer.SDRToHDRStrength"
        let oldEnabled = UserDefaults.standard.object(forKey: enabledKey)
        let oldStrength = UserDefaults.standard.object(forKey: strengthKey)
        defer {
            for (key, value) in [(enabledKey, oldEnabled), (strengthKey, oldStrength)] {
                if let value {
                    UserDefaults.standard.set(value, forKey: key)
                } else {
                    UserDefaults.standard.removeObject(forKey: key)
                }
            }
        }

        UserDefaults.standard.removeObject(forKey: enabledKey)
        UserDefaults.standard.removeObject(forKey: strengthKey)
        XCTAssertFalse(ViewPreferences.sdrToHDREnabled, "全局开关默认关闭")
        XCTAssertEqual(ViewPreferences.sdrToHDRStrength, 0.5, "强度默认 50%")
        ViewPreferences.sdrToHDREnabled = true
        XCTAssertTrue(ViewPreferences.sdrToHDREnabled, "开关应跨启动持久化")

        ViewPreferences.sdrToHDRStrength = 0.37
        XCTAssertEqual(ViewPreferences.sdrToHDRStrength, 0.4, "强度应吸附到 10% 档位")
        ViewPreferences.sdrToHDRStrength = 1.0
        XCTAssertEqual(ViewPreferences.sdrToHDRStrength, 1.0)
    }

    func testRawExtendedDynamicRangeDefaultsAndClamps() {
        let key = "HDRViewer.RawExtendedDynamicRange"
        let oldValue = UserDefaults.standard.object(forKey: key)
        defer {
            if let oldValue {
                UserDefaults.standard.set(oldValue, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        UserDefaults.standard.removeObject(forKey: key)
        XCTAssertEqual(
            ViewPreferences.rawExtendedDynamicRangeAmount,
            RawImageDecoder.defaultExtendedDynamicRangeAmount,
            "默认跟随 CIRAWFilter 的 1.0"
        )

        ViewPreferences.rawExtendedDynamicRangeAmount = 1.74
        XCTAssertEqual(ViewPreferences.rawExtendedDynamicRangeAmount, 1.7, "应吸附到 0.1 档位")
        ViewPreferences.rawExtendedDynamicRangeAmount = -1
        XCTAssertEqual(ViewPreferences.rawExtendedDynamicRangeAmount, 0, "下限为 0")
        ViewPreferences.rawExtendedDynamicRangeAmount = 5
        XCTAssertEqual(ViewPreferences.rawExtendedDynamicRangeAmount, 2, "上限为 2")
    }

    /// 解码上限是按机型实测出的常数：EDR 0/1/2 → 1.0×/2.96×/6.40×。
    func testRawHeadroomCeilingMatchesMeasuredConstants() {
        XCTAssertEqual(
            RawImageDecoder.headroomCeiling(forExtendedDynamicRangeAmount: 0),
            1.0,
            accuracy: 1e-4
        )
        XCTAssertEqual(
            RawImageDecoder.headroomCeiling(forExtendedDynamicRangeAmount: 1),
            2.96,
            accuracy: 1e-3
        )
        XCTAssertEqual(
            RawImageDecoder.headroomCeiling(forExtendedDynamicRangeAmount: 2),
            6.40,
            accuracy: 1e-3
        )
        // 中间档位线性插值，且单调递增。
        let mid = RawImageDecoder.headroomCeiling(forExtendedDynamicRangeAmount: 1.5)
        XCTAssertGreaterThan(mid, 2.96)
        XCTAssertLessThan(mid, 6.40)
        // 越界与非法输入都要收敛到合法档位。
        XCTAssertEqual(
            RawImageDecoder.headroomCeiling(forExtendedDynamicRangeAmount: 9),
            6.40,
            accuracy: 1e-3
        )
        XCTAssertEqual(
            RawImageDecoder.headroomCeiling(forExtendedDynamicRangeAmount: .nan),
            2.96,
            accuracy: 1e-3,
            "非法值回落到默认档位"
        )
    }
}
