import AppKit
import CoreGraphics
import Darwin

/// 读取当前显示器亮度。
///
/// macOS 没有公开的屏幕亮度 API；DisplayServices 的只读 SPI 在 Apple
/// Silicon 上可用。读不到时返回 nil，界面显示“—”，不影响 headroom 展示。
enum DisplayBrightness {
    private typealias GetBrightness = @convention(c) (
        CGDirectDisplayID,
        UnsafeMutablePointer<Float>
    ) -> Int32
    private typealias CanChangeBrightness = @convention(c) (CGDirectDisplayID) -> Bool

    private static let getBrightness: GetBrightness? = {
        displayServicesSymbol("DisplayServicesGetBrightness")
    }()
    private static let canChangeBrightness: CanChangeBrightness? = {
        displayServicesSymbol("DisplayServicesCanChangeBrightness")
    }()

    /// 0...1；无背光/外接屏不支持时返回 nil。
    static func forScreen(_ screen: NSScreen?) -> Float? {
        guard let getBrightness else { return nil }
        let screenNumber = screen?.deviceDescription[
            NSDeviceDescriptionKey("NSScreenNumber")
        ] as? NSNumber
        let displayID = screenNumber?.uint32Value ?? CGMainDisplayID()

        // 某些外接屏会返回 1.0 但不是可调背光；这种情况显示“—”更诚实。
        if let canChangeBrightness, !canChangeBrightness(displayID) {
            return nil
        }

        var value: Float = 0
        guard getBrightness(displayID, &value) == 0 else { return nil }
        return min(max(value, 0), 1)
    }

    private static func displayServicesSymbol<T>(_ name: String) -> T? {
        let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
        guard let handle = dlopen(path, RTLD_NOW),
              let symbol = dlsym(handle, name)
        else { return nil }
        return unsafeBitCast(symbol, to: T.self)
    }
}
