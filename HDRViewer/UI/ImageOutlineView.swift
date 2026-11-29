import AppKit

/// 侧边栏目录树的键盘处理。
///
/// 树里只有文件夹，`←` / `→` 的折叠与展开沿用 `NSOutlineView` 的原生行为；
/// 这里只接管播放控制与 `Return` 切换展开。
final class ImageOutlineView: NSOutlineView {
    var onTogglePlayback: (() -> Void)?
    var onPreviousFrame: (() -> Void)?
    var onNextFrame: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 49: // 空格
            onTogglePlayback?()
        case 43: // ,
            onPreviousFrame?()
        case 47: // .
            onNextFrame?()
        case 36, 76: // Return / Enter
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
}
