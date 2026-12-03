import XCTest
import AppKit

final class InteractiveMTKViewTests: XCTestCase {
    func testZoomAnchorConvertsToYDownForUnflippedView() throws {
        _ = AppKitBootstrap.application

        let frame = NSRect(x: 0, y: 0, width: 200, height: 100)
        let view = InteractiveMTKView(frame: frame)
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = view

        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: NSPoint(x: 50, y: 20),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 2,
            pressure: 0
        ))

        XCTAssertFalse(view.isFlipped)
        let anchor = view.viewAnchor(fromWindowPoint: NSPoint(x: 50, y: 20))
        XCTAssertEqual(anchor.x, 50, accuracy: 0.001)
        // AppKit 窗口坐标 y=20 在 100pt 高视图里，y-down 应为 80。
        XCTAssertEqual(anchor.y, 80, accuracy: 0.001)

        // 鼠标滚轮事件仍使用事件自身的窗口坐标（也是 y-up，转成 y-down）。
        let wheelAnchor = view.zoomAnchor(for: event)
        XCTAssertEqual(wheelAnchor.x, 50, accuracy: 0.001)
        XCTAssertEqual(wheelAnchor.y, 80, accuracy: 0.001)

        var doubleClickAnchor: CGPoint?
        view.onDoubleClick = { doubleClickAnchor = $0 }
        view.mouseDown(with: event)
        let capturedAnchor = try XCTUnwrap(doubleClickAnchor)
        XCTAssertEqual(capturedAnchor.x, 50, accuracy: 0.001)
        XCTAssertEqual(capturedAnchor.y, 80, accuracy: 0.001)
    }

    func testBoundarySelectionKeys() throws {
        XCTAssertEqual(KeyCode.boundarySelection(for: try keyEvent(KeyCode.home)), false)
        XCTAssertEqual(KeyCode.boundarySelection(for: try keyEvent(KeyCode.end)), true)
        XCTAssertEqual(
            KeyCode.boundarySelection(for: try keyEvent(KeyCode.leftArrow, modifiers: .command)),
            false
        )
        XCTAssertEqual(
            KeyCode.boundarySelection(for: try keyEvent(KeyCode.rightArrow, modifiers: .command)),
            true
        )
        XCTAssertNil(KeyCode.boundarySelection(for: try keyEvent(KeyCode.leftArrow)))
        XCTAssertNil(KeyCode.boundarySelection(for: try keyEvent(KeyCode.rightArrow, modifiers: .command.union(.shift))))
        XCTAssertNil(KeyCode.boundarySelection(for: try keyEvent(KeyCode.home, modifiers: .control)))
        XCTAssertNil(KeyCode.boundarySelection(for: try keyEvent(KeyCode.end, modifiers: .option)))
    }

    private func keyEvent(
        _ keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: keyCode
        ))
    }
}
