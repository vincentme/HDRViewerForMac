import AppKit

/// AppKit keyCode 常量，避免各视图重复写裸数字。
enum KeyCode {
    static let leftArrow: UInt16 = 123
    static let rightArrow: UInt16 = 124
    static let downArrow: UInt16 = 125
    static let upArrow: UInt16 = 126
    static let returnKey: UInt16 = 36
    static let keypadEnter: UInt16 = 76
    static let escape: UInt16 = 53
    static let home: UInt16 = 115
    static let end: UInt16 = 119
    static let space: UInt16 = 49
    static let comma: UInt16 = 43
    static let period: UInt16 = 47
    static let delete: UInt16 = 51

    static func boundarySelection(for event: NSEvent) -> Bool? {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers == .command {
            if event.keyCode == leftArrow { return false }
            if event.keyCode == rightArrow { return true }
        }
        guard modifiers.isEmpty else { return nil }
        if event.keyCode == home { return false }
        if event.keyCode == end { return true }
        return nil
    }

    static func isReturn(_ code: UInt16) -> Bool {
        code == returnKey || code == keypadEnter
    }
}
