import AppKit

final class MainViewController: NSViewController {
    private let browserViewController = BrowserViewController()
    private let imageViewController = ImageViewController()
    private let scanner = FolderScanner()
    private let loader = ImageLoader()
    private let recentFolders = RecentFoldersStore()
    private let folderWatcher = FolderWatcher()

    private let openButton = NSButton(title: "打开文件夹", target: nil, action: nil)
    private let recentButton = NSPopUpButton(frame: .zero, pullsDown: true)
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
    private var isScanning = false
    private var pendingRescan = false
    private var lastSkippedCount = 0
    private var statusResetWorkItem: DispatchWorkItem?
    private var rootURL: URL?
    private var scope: FolderScope = .currentFolder
    private(set) var showsDebugInfo = UserDefaults.standard.bool(forKey: "HDRViewer.showDebugInfo")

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

        recentButton.bezelStyle = .rounded
        recentButton.controlSize = .regular
        recentButton.setContentHuggingPriority(.required, for: .horizontal)
        recentButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 96).isActive = true
        rebuildRecentMenu()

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

        let stack = NSStackView(views: [openButton, recentButton, refreshButton, scopeControl, pathLabel, spacer, statusLabel])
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
        // 键盘导航统一交给文件列表；点击图像时把焦点还回列表。
        imageViewController.onActivate = { [weak self] in
            self?.browserViewController.focus()
        }
        folderWatcher.onChange = { [weak self] change in
            self?.handleFolderChange(change)
        }
        imageViewController.setDebugInfoVisible(showsDebugInfo)
        imageViewController.clear()
    }

    deinit {
        folderWatcher.stop()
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
            recentFolders.remove(url)
            rebuildRecentMenu()
            return
        }

        rootURL = url
        pathLabel.stringValue = url.path
        view.window?.title = "HDR Viewer — \(url.lastPathComponent)"
        refreshButton.isEnabled = true
        recentFolders.add(url)
        rebuildRecentMenu()
        browserViewController.clearThumbnailCache()
        folderWatcher.start(url: url)
        startScan(preserveSelection: false)
    }

    @objc private func openRecent(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        openFolder(at: url)
    }

    private func rebuildRecentMenu() {
        if recentButton.menu == nil {
            recentButton.menu = NSMenu()
        }
        recentButton.removeAllItems()
        recentButton.addItem(withTitle: "最近")

        let urls = recentFolders.urls
        guard !urls.isEmpty else {
            let empty = NSMenuItem(title: "暂无最近文件夹", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            recentButton.menu?.addItem(empty)
            return
        }

        for url in urls {
            let item = NSMenuItem(
                title: url.lastPathComponent,
                action: #selector(openRecent(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = url
            item.toolTip = url.path
            recentButton.menu?.addItem(item)
        }
    }

    @objc private func refreshClicked(_ sender: Any?) {
        refresh()
    }

    func refresh() {
        guard rootURL != nil else { return }
        startScan()
    }

    func toggleDebugInfo() {
        showsDebugInfo.toggle()
        UserDefaults.standard.set(showsDebugInfo, forKey: "HDRViewer.showDebugInfo")
        imageViewController.setDebugInfoVisible(showsDebugInfo)
    }

    /// 切换增益图融合实现并重新解码当前图像。
    func toggleSelfFusion() {
        let enabled = !DecodePreferences.useSelfFusion
        UserDefaults.standard.set(enabled, forKey: DecodePreferences.selfFusionKey)
        NSLog("[HDRViewer] self fusion \(enabled ? "on" : "off")")

        if let item = browserViewController.selectedItem {
            loadImage(item)
        }
    }

    /// 菜单入口：清理缩略图磁盘缓存。
    func clearThumbnailCache() {        guard let window = view.window else { return }

        browserViewController.thumbnailCacheSize { [weak self] bytes in
            guard let self else { return }
            let sizeText = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)

            let alert = NSAlert()
            alert.messageText = "清理缩略图缓存？"
            alert.informativeText = "当前占用 \(sizeText)。清理后列表缩略图会重新生成，原图不受影响。"
            alert.addButton(withTitle: "清理")
            alert.addButton(withTitle: "取消")

            alert.beginSheetModal(for: window) { response in
                guard response == .alertFirstButtonReturn else { return }

                self.browserViewController.clearThumbnailDiskCache { [weak self] released in
                    guard let self else { return }
                    let freedText = ByteCountFormatter.string(fromByteCount: released, countStyle: .file)
                    self.showTransientStatus("已清理缩略图缓存 \(freedText)")
                    NSLog("[HDRViewer] thumbnail cache cleared by user: \(released) bytes")
                }
            }
        }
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

    private func startScan(preserveSelection: Bool = true) {
        guard let rootURL else { return }

        scanTask?.cancel()
        scanGeneration &+= 1
        let generation = scanGeneration
        let previous = preserveSelection ? browserViewController.selectedItem : nil

        if !preserveSelection {
            browserViewController.clear()
            imageViewController.clear()
        }
        browserViewController.beginScanning()
        statusLabel.stringValue = "扫描中…"
        NSLog("[HDRViewer] scan \(rootURL.path) mode=\(scope == .currentFolder ? "current" : "recursive")")

        isScanning = true
        scanTask = scanner.scan(root: rootURL, scope: scope) { [weak self] result in
            guard let self, self.scanGeneration == generation else { return }

            self.isScanning = false
            self.lastSkippedCount = result.skippedCount
            NSLog("[HDRViewer] scan done items=\(result.items.count) skipped=\(result.skippedCount)")
            self.browserViewController.setItems(result.items)
            self.updateStatus(count: result.items.count)

            // 文件监听触发的重扫优先保留当前查看的图像，避免每次变更都重新解码。
            if let previous, let restored = result.items.first(where: { $0.url == previous.url }) {
                let changed = restored.modificationDate != previous.modificationDate
                self.browserViewController.select(item: restored, notify: false)
                if changed {
                    self.loadImage(restored)
                }
            } else if let first = result.items.first {
                self.browserViewController.select(item: first)
            } else {
                self.imageViewController.showMessage("这个文件夹里没有可显示的图像")
            }

            if self.pendingRescan {
                self.pendingRescan = false
                self.startScan()
            }
        }

        browserViewController.focus()
    }

    private func updateStatus(count: Int) {
        let suffix = lastSkippedCount > 0 ? "，跳过 \(lastSkippedCount) 项" : ""
        statusLabel.stringValue = "\(count) 张\(suffix)"
    }

    /// 在状态栏短暂显示提示，几秒后恢复成张数。
    private func showTransientStatus(_ text: String) {
        statusResetWorkItem?.cancel()
        statusLabel.stringValue = text

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.updateStatus(count: self.browserViewController.items.count)
        }
        statusResetWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: workItem)
    }

    private func handleFolderChange(_ change: FolderChange) {
        guard let rootURL else { return }

        if change.needsFullRescan {
            NSLog("[HDRViewer] FSEvents full rescan events=\(change.paths.count)")
            if isScanning {
                pendingRescan = true
            } else {
                startScan()
            }
            return
        }

        // 扫描过程中列表还是半成品，先记账，等这次扫描结束再重扫。
        guard !isScanning else {
            pendingRescan = true
            return
        }

        scanGeneration &+= 1
        let generation = scanGeneration
        NSLog("[HDRViewer] FSEvents diff events=\(change.paths.count)")

        scanner.diff(paths: change.paths, root: rootURL, scope: scope) { [weak self] diff in
            guard let self, self.scanGeneration == generation else { return }
            self.apply(diff)
        }
    }

    /// 用 diff 结果更新列表，只有当前查看的文件内容变化时才重新解码。
    private func apply(_ diff: FolderDiff) {
        guard !diff.removals.isEmpty
            || !diff.removedDirectoryPrefixes.isEmpty
            || !diff.moves.isEmpty
            || !diff.upserts.isEmpty
        else {
            return
        }

        let currentItems = browserViewController.items
        var itemsByURL = Dictionary(currentItems.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })

        // 目录改名：按前缀迁移已有项，内容和缩略图都沿用。
        for move in diff.moves {
            let fromPrefix = move.fromPath + "/"
            let toPrefix = move.toPath + "/"
            for (url, item) in itemsByURL.filter({ $0.key.path.hasPrefix(fromPrefix) }) {
                let suffix = String(url.path.dropFirst(fromPrefix.count))
                let newURL = URL(fileURLWithPath: toPrefix + suffix)
                let displayPath = move.displayPrefix.isEmpty
                    ? newURL.lastPathComponent
                    : move.displayPrefix + "/" + suffix
                itemsByURL.removeValue(forKey: url)
                itemsByURL[newURL] = ImageItem(
                    url: newURL,
                    displayPath: displayPath,
                    modificationDate: item.modificationDate,
                    fileID: item.fileID
                )
            }
        }

        for url in diff.removals {
            itemsByURL.removeValue(forKey: url)
        }
        if !diff.removedDirectoryPrefixes.isEmpty {
            itemsByURL = itemsByURL.filter { entry in
                !diff.removedDirectoryPrefixes.contains { entry.key.path.hasPrefix($0 + "/") }
            }
        }

        var changedURLs = Set<URL>()
        for item in diff.upserts {
            if let old = itemsByURL[item.url], old != item {
                changedURLs.insert(item.url)
            }
            itemsByURL[item.url] = item
        }

        let newItems = itemsByURL.values.sorted(by: FolderScanner.isOrderedBefore)
        guard newItems != currentItems else { return }

        NSLog("[HDRViewer] diff applied items=\(newItems.count) removals=\(diff.removals.count) prefixes=\(diff.removedDirectoryPrefixes.count) moves=\(diff.moves.count) upserts=\(diff.upserts.count)")

        let previous = browserViewController.selectedItem
        let previousChanged = previous.map { changedURLs.contains($0.url) } ?? false

        browserViewController.applyDiff(newItems, changedURLs: changedURLs)
        updateStatus(count: newItems.count)

        if let selected = browserViewController.selectedItem {
            if selected.url == previous?.url {
                if previousChanged { loadImage(selected) }
            } else if let previous, selected.fileID == previous.fileID {
                // 文件只是被改名/移动，画面不变，只更新 HUD 路径。
                imageViewController.updateFileName(selected.displayPath)
            }
        } else if let first = newItems.first {
            browserViewController.select(item: first)
        } else {
            // 列表被删空时清掉旧纹理，避免残留上一张图像。
            imageViewController.clear()
            imageViewController.showMessage("这个文件夹里没有可显示的图像")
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
