import AppKit

final class MainViewController: NSViewController {
    private let browserViewController = BrowserViewController()
    private let imageViewController = ImageViewController()
    private let scanner = FolderScanner()
    private let loader = ImageLoader()

    private let openButton = NSButton(title: "打开文件夹", target: nil, action: nil)
    private let refreshButton = NSButton(title: "刷新", target: nil, action: nil)
    private let scopeControl = NSSegmentedControl(
        labels: ["当前文件夹", "包含子目录"],
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let pathLabel = NSTextField(labelWithString: "未选择文件夹")
    private let statusLabel = NSTextField(labelWithString: "")

    private var scanTask: ScanTask?
    private var scanGeneration: UInt64 = 0
    private var rootURL: URL?
    private var scope: FolderScope = .currentFolder

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        buildUI()
    }

    private func buildUI() {
        let topBar = NSVisualEffectView()
        topBar.material = .headerView
        topBar.blendingMode = .withinWindow
        topBar.state = .active
        topBar.translatesAutoresizingMaskIntoConstraints = false

        openButton.target = self
        openButton.action = #selector(openFolder(_:))
        openButton.bezelStyle = .rounded

        refreshButton.target = self
        refreshButton.action = #selector(refreshClicked(_:))
        refreshButton.bezelStyle = .rounded
        refreshButton.isEnabled = false

        scopeControl.selectedSegment = 0
        scopeControl.target = self
        scopeControl.action = #selector(scopeChanged(_:))

        pathLabel.textColor = .secondaryLabelColor
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        statusLabel.textColor = .secondaryLabelColor
        statusLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        statusLabel.setContentHuggingPriority(.required, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [openButton, refreshButton, scopeControl, pathLabel, spacer, statusLabel])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(stack)
        view.addSubview(topBar)

        let splitViewController = NSSplitViewController()
        splitViewController.splitView.isVertical = true
        splitViewController.splitView.dividerStyle = .thin

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: browserViewController)
        sidebarItem.minimumThickness = 240
        sidebarItem.maximumThickness = 520
        sidebarItem.canCollapse = true
        splitViewController.addSplitViewItem(sidebarItem)
        splitViewController.addSplitViewItem(NSSplitViewItem(viewController: imageViewController))

        addChild(splitViewController)
        let splitView = splitViewController.view
        splitView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(splitView)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 46),

            stack.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -12),
            stack.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            splitView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            splitView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            splitView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            splitView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        browserViewController.onSelect = { [weak self] item in
            self?.loadImage(item)
        }
        imageViewController.clear()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        browserViewController.focus()
    }

    @objc func openFolder(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = "打开"
        panel.message = "选择一个包含图像的文件夹"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        openFolder(at: url)
    }

    func openFolder(at url: URL) {
        loadViewIfNeeded()

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            NSLog("[HDRViewer] not a directory: \(url.path)")
            return
        }

        rootURL = url
        pathLabel.stringValue = url.path
        view.window?.title = "HDR Viewer — \(url.lastPathComponent)"
        refreshButton.isEnabled = true
        startScan()
    }

    @objc private func refreshClicked(_ sender: Any?) {
        refresh()
    }

    func refresh() {
        guard rootURL != nil else { return }
        startScan()
    }

    func selectPreviousImage() {
        browserViewController.selectRelative(offset: -1)
    }

    func selectNextImage() {
        browserViewController.selectRelative(offset: 1)
    }

    @objc private func scopeChanged(_ sender: NSSegmentedControl) {
        setScope(FolderScope(rawValue: sender.selectedSegment) ?? .currentFolder)
    }

    func setScope(_ newScope: FolderScope) {
        loadViewIfNeeded()
        scope = newScope
        scopeControl.selectedSegment = newScope.rawValue
        if rootURL != nil {
            startScan()
        }
    }

    private func startScan() {
        guard let rootURL else { return }

        scanTask?.cancel()
        scanGeneration &+= 1
        let generation = scanGeneration

        browserViewController.clear()
        imageViewController.clear()
        statusLabel.stringValue = "扫描中…"
        NSLog("[HDRViewer] scan \(rootURL.path) mode=\(scope == .currentFolder ? "current" : "recursive")")

        scanTask = scanner.scan(root: rootURL, scope: scope) { [weak self] result in
            guard let self, self.scanGeneration == generation else { return }

            NSLog("[HDRViewer] scan done items=\(result.items.count) skipped=\(result.skippedCount)")
            self.browserViewController.setItems(result.items)
            let suffix = result.skippedCount > 0 ? "，跳过 \(result.skippedCount) 项" : ""
            self.statusLabel.stringValue = "\(result.items.count) 张\(suffix)"

            if let first = result.items.first {
                self.browserViewController.select(item: first)
            } else {
                self.imageViewController.showMessage("这个文件夹里没有可显示的图像")
            }
        }
    }

    private func loadImage(_ item: ImageItem) {
        NSLog("[HDRViewer] decode \(item.url.path)")
        imageViewController.showLoading(fileName: item.displayPath)

        loader.load(url: item.url) { [weak self] result in
            guard let self else { return }

            switch result {
            case .success(let loaded):
                self.imageViewController.display(loaded, fileName: item.displayPath)
            case .failure(let error):
                self.imageViewController.showMessage("无法解码 \(item.displayPath)：\(error.localizedDescription)")
            }
        }
    }
}
