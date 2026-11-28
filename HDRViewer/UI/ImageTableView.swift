import AppKit

final class ImageTableView: NSTableView {
    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: // ←
            onPrevious?()
        case 124: // →
            onNext?()
        case 125, 126: // ↓ / ↑
            // 上下键不再切换图像；列表用鼠标/触控板滚动。
            return
        default:
            super.keyDown(with: event)
        }
    }
}
