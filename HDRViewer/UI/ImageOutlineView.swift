import AppKit

/// 侧边栏目录树的键盘处理。
///
/// 树里只有文件夹，`←` / `→` 的折叠与展开沿用 `NSOutlineView` 的原生行为；
/// 这里只接管播放控制与 `Return` 切换展开。
final class ImageOutlineView: NSOutlineView {
    var onTogglePlayback: (() -> Void)?
    var onPreviousFrame: (() -> Void)?
    var onNextFrame: (() -> Void)?
    /// 单击了某一行（不是展开三角），用于把键盘焦点交给胶片条。
    var onRowClicked: (() -> Void)?

    #if DEBUG
    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.selectedRow >= 0,
                  let rowView = self.rowView(atRow: self.selectedRow, makeIfNecessary: false)
            else { return }
            NSLog("[HDRViewer] row bg=\(String(describing: rowView.backgroundColor)) emphasized=\(rowView.isEmphasized) selected=\(rowView.isSelected) appearance=\(rowView.effectiveAppearance.name.rawValue) app=\(NSApp.effectiveAppearance.name.rawValue)")
        }
        return result
    }
    #endif

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: point)
        let outlineCell = clickedRow >= 0 ? frameOfOutlineCell(atRow: clickedRow) : .zero
        let inDisclosure = outlineCell.contains(point)

        super.mouseDown(with: event)

        guard clickedRow >= 0, !inDisclosure, selectedRow == clickedRow else { return }
        onRowClicked?()
    }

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
