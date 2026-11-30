import AppKit

/// 侧边栏目录树的键盘处理。
///
/// 焦点始终留在这棵树上：↑/↓ 选目录、Return 切换网格/单张、⌥Return 展开/折叠、
/// ←/→ 在当前目录有图时直接切图；当前目录没有图片时 ←/→ 回到
/// `NSOutlineView` 原生的折叠/展开。
final class ImageOutlineView: NSOutlineView {
    var onTogglePlayback: (() -> Void)?
    var onPreviousFrame: (() -> Void)?
    var onNextFrame: (() -> Void)?
    /// 当前目录有图片时，←/→ 切图；返回是否处理了该按键。
    var onNavigateImage: ((Int) -> Bool)?
    /// Return：在单张与网格模式之间切换。
    var onToggleViewMode: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case KeyCode.leftArrow, KeyCode.rightArrow:
            let offset = event.keyCode == KeyCode.rightArrow ? 1 : -1
            if onNavigateImage?(offset) == true { return }
            super.keyDown(with: event)
        case KeyCode.space:
            onTogglePlayback?()
        case KeyCode.comma:
            onPreviousFrame?()
        case KeyCode.period:
            onNextFrame?()
        case KeyCode.returnKey, KeyCode.keypadEnter:
            if !event.modifierFlags.contains(.option), let onToggleViewMode {
                onToggleViewMode()
                return
            }
            guard let node = selectedRow >= 0 ? item(atRow: selectedRow) as? BrowserNode : nil,
                  !node.children.isEmpty
            else {
                super.keyDown(with: event)
                return
            }
            if isItemExpanded(node) {
                collapseItem(node)
            } else {
                expandItem(node)
            }
        default:
            super.keyDown(with: event)
        }
    }

    /// Cmd+A 也不能把侧栏变成多选。
    override func selectAll(_ sender: Any?) {
        guard selectedRow >= 0 else { return }
        selectRowIndexes(IndexSet(integer: selectedRow), byExtendingSelection: false)
    }
}
