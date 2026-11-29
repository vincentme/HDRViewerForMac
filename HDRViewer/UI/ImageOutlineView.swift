import AppKit

/// 侧边栏列表。
///
/// 键盘约定：
/// - 文件夹行上 `←` / `→` 折叠、展开（交给 `NSOutlineView` 的原生行为）
/// - 图片行上 `←` / `→` 切换上一张 / 下一张；`↑` / `↓` 始终移动选中行
/// - `空格` 播放/暂停，`,` / `.` 逐帧，`Return` 展开/折叠文件夹
final class ImageOutlineView: NSOutlineView {
    var onPreviousImage: (() -> Void)?
    var onNextImage: (() -> Void)?
    var onTogglePlayback: (() -> Void)?
    var onPreviousFrame: (() -> Void)?
    var onNextFrame: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let node = selectedRow >= 0 ? item(atRow: selectedRow) as? BrowserNode : nil
        let onFolder = node?.isFolder ?? false

        switch event.keyCode {
        case 123: // ←
            if onFolder {
                super.keyDown(with: event)
            } else {
                onPreviousImage?()
            }
        case 124: // →
            if onFolder {
                super.keyDown(with: event)
            } else {
                onNextImage?()
            }
        case 49: // 空格
            onTogglePlayback?()
        case 43: // ,
            onPreviousFrame?()
        case 47: // .
            onNextFrame?()
        case 36, 76: // Return / Enter
            if onFolder, let node {
                if isItemExpanded(node) {
                    collapseItem(node)
                } else {
                    expandItem(node)
                }
            } else {
                super.keyDown(with: event)
            }
        default:
            super.keyDown(with: event)
        }
    }
}
