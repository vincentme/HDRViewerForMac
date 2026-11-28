import AppKit

final class MainWindowController: NSWindowController {
    private let mainViewController = MainViewController()

    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "HDR Viewer"
        window.minSize = NSSize(width: 900, height: 600)
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrameAutosaveName("HDRViewer.MainWindow")

        self.init(window: window)
        window.contentViewController = mainViewController
    }

    override func windowDidLoad() {
        super.windowDidLoad()
        window?.makeKeyAndOrderFront(nil)
    }

    @objc func openFolder(_ sender: Any?) {
        mainViewController.openFolder(sender)
    }

    func openFolder(at url: URL) {
        mainViewController.openFolder(at: url)
    }

    func setScope(_ scope: FolderScope) {
        mainViewController.setScope(scope)
    }

    @objc func refresh(_ sender: Any?) {
        mainViewController.refresh()
    }

    @objc func previousImage(_ sender: Any?) {
        mainViewController.selectPreviousImage()
    }

    @objc func nextImage(_ sender: Any?) {
        mainViewController.selectNextImage()
    }
}
