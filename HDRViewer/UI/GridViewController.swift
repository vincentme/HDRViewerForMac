import AppKit

/// 中间画布的网格总览：当前目录的直接图片，单选，双击/Return 进入单张。
///
/// 网格是覆盖在预览之上的独立层，胶片条仍然保留并同步选中；
/// 底部 section inset 会为悬浮胶片条让出空间。
final class GridViewController: ThumbnailBrowserViewController {
    var onOpenImage: ((ImageItem) -> Void)?
    /// 当前排序结果（未应用筛选），供胶片条和单张模式的前后导航复用。
    var onOrderedImagesChange: (([ImageItem]) -> Void)?
    /// 排序方式变化（网格头部或单张模式控件），用于同步另一处控件。
    var onSortChange: ((GridSortKey, Bool) -> Void)?

    private static let sectionHeaderHeight: CGFloat = 36
    private static let sectionHeaderIdentifier = NSUserInterfaceItemIdentifier("GridSectionHeader")

    private let titleLabel = NSTextField(labelWithString: L10n.t("网格", "Grid"))
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let groupingControl = NSSegmentedControl(
        labels: [L10n.t("全部", "All"), L10n.t("年", "Year"), L10n.t("月", "Month")],
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let sortPopup = NSPopUpButton()
    private let groupDatePopup = NSPopUpButton()
    private let groupDateLabel = NSTextField(labelWithString: L10n.t("分组时间", "Group by"))
    private let sortLabel = NSTextField(labelWithString: L10n.t("排序依据", "Sort by"))
    private let directionButton = NSButton()
    private let filterField = NSSearchField()
    private let hintLabel = EmptyStateView(font: .systemFont(ofSize: 13), color: .secondaryLabelColor)
    private let flowLayout = NSCollectionViewFlowLayout()

    private var currentColumns = 1
    private var bottomOverlayInset: CGFloat = 0
    /// zen / 网格切换会改变可视宽度，等布局稳定后再把选中格滚回来。
    private var revealAfterLayout = false
    private var groupGranularity: GridGroupGranularity = ViewPreferences.gridGranularity
    private var groupDateSource: GridGroupDateSource = ViewPreferences.gridGroupDateSource
    private var sortKey: GridSortKey = ViewPreferences.gridSort
    private var sortAscending = ViewPreferences.gridSortAscending
    private var collapsedGroupKeys: Set<String> = []
    private var latestImages: [ImageItem] = []
    private var latestDates: [String: Date] = [:]
    /// 按当前排序键排好序的全量图片；不带网格筛选，供单张模式复用。
    private(set) var orderedImages: [ImageItem] = []
    private var currentFolderKey = ""
    private struct CachedGrouping {
        let version: Int
        let sections: [ThumbnailSection]
    }
    private var groupingCache: [String: CachedGrouping] = [:]
    private var groupingCacheOrder: [String] = []
    private let groupingCacheLimit = 4
    /// 图片列表 / 筛选词 / 日期表变化时递增，用来做廉价的缓存校验。
    private var imagesVersion = 0
    private var groupingVersion = 0
    private var filteredCache: (query: String, imagesVersion: Int, items: [ImageItem])?
    private var filterQuery = ""
    private var filterWorkItem: DispatchWorkItem?
    private var folderEmptyHint = ""
    private var lastSelectedItem: ImageItem?
    private var groupingToken: UInt64 = 0
    private var dateRequestToken: UInt64 = 0
    private var datesResolved = false
    private var dateResolutionInFlight = false
    private var magnifyAccumulator: CGFloat = 0
    /// 大目录的排序/分组在后台执行，主线程只应用结果。
    private let orderingQueue = DispatchQueue(
        label: "com.yunlu.HDRViewer.grid-ordering",
        qos: .userInitiated
    )
    private var orderingToken: UInt64 = 0
    private static let backgroundOrderingThreshold = 400

    override func loadView() {
        view = ThemedBackgroundView()
        view.wantsLayer = true
        view.layer?.masksToBounds = true

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        subtitleLabel.font = .systemFont(ofSize: 11)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        groupingControl.segmentStyle = .rounded
        groupingControl.controlSize = .small
        groupingControl.selectedSegment = groupGranularity.rawValue
        groupingControl.setAccessibilityLabel(L10n.t("网格分组粒度", "Grid grouping granularity"))
        groupingControl.target = self
        groupingControl.action = #selector(groupingChanged)
        groupingControl.setWidth(38, forSegment: 0)
        groupingControl.setWidth(30, forSegment: 1)
        groupingControl.setWidth(30, forSegment: 2)
        groupingControl.setContentHuggingPriority(.required, for: .horizontal)
        groupingControl.toolTip = L10n.t(
            "全部：平铺；年/月：按分组时间分组。排序依据为日期时自动跟随排序日期",
            "All: flat; Year/Month: group by the grouping date. Follows the sort date when sorting by date"
        )

        for label in [groupDateLabel, sortLabel] {
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
            label.setContentHuggingPriority(.required, for: .horizontal)
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
        }

        groupDatePopup.addItems(withTitles: GridGroupDateSource.allCases.map(\.title))
        groupDatePopup.selectItem(at: groupDateSource.rawValue)
        groupDatePopup.controlSize = .small
        groupDatePopup.setAccessibilityLabel(L10n.t("网格分组时间", "Grid grouping date"))
        groupDatePopup.target = self
        groupDatePopup.action = #selector(groupDateChanged)
        groupDatePopup.setContentHuggingPriority(.required, for: .horizontal)
        groupDatePopup.toolTip = groupDateSource.toolTip

        sortPopup.addItems(withTitles: GridSortKey.allCases.map(\.title))
        sortPopup.selectItem(at: sortKey.rawValue)
        sortPopup.controlSize = .small
        sortPopup.setAccessibilityLabel(L10n.t("网格排序方式", "Grid sort order"))
        sortPopup.target = self
        sortPopup.action = #selector(sortChanged)
        sortPopup.setContentHuggingPriority(.required, for: .horizontal)
        sortPopup.toolTip = L10n.t("网格排序方式", "Grid sort")

        directionButton.title = sortAscending ? "↑" : "↓"
        directionButton.isBordered = false
        directionButton.bezelStyle = .inline
        directionButton.font = .systemFont(ofSize: 13, weight: .semibold)
        directionButton.setAccessibilityLabel(L10n.t("排序方向", "Sort direction"))
        directionButton.target = self
        directionButton.action = #selector(sortDirectionChanged)
        directionButton.toolTip = sortAscending
            ? L10n.t("当前升序，点击切换为降序", "Ascending; click for descending")
            : L10n.t("当前降序，点击切换为升序", "Descending; click for ascending")
        directionButton.translatesAutoresizingMaskIntoConstraints = false

        filterField.placeholderString = L10n.t("筛选文件名", "Filter file name")
        filterField.setAccessibilityLabel(L10n.t("筛选文件名", "Filter by file name"))
        filterField.controlSize = .small
        filterField.target = self
        filterField.action = #selector(filterChanged)
        filterField.sendsSearchStringImmediately = true
        filterField.translatesAutoresizingMaskIntoConstraints = false
        filterField.widthAnchor.constraint(equalToConstant: 150).isActive = true

        let controls = NSStackView(views: [
            groupingControl,
            groupDateLabel,
            groupDatePopup,
            sortLabel,
            sortPopup,
            directionButton,
            filterField
        ])
        controls.orientation = .horizontal
        controls.alignment = .centerY
        controls.spacing = 8
        controls.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(controls)

        let header = NSStackView(views: [titleLabel, subtitleLabel])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 10
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)

        flowLayout.scrollDirection = .vertical
        flowLayout.minimumInteritemSpacing = GridLayout.itemSpacing
        flowLayout.minimumLineSpacing = GridLayout.itemSpacing
        flowLayout.sectionInset = NSEdgeInsets(
            top: 8,
            left: GridLayout.sectionInset,
            bottom: 20,
            right: GridLayout.sectionInset
        )
        flowLayout.headerReferenceSize = NSSize(width: 0, height: Self.sectionHeaderHeight)
        flowLayout.sectionHeadersPinToVisibleBounds = true

        installCollectionView(
            layout: flowLayout,
            cellType: GridItem.self,
            identifier: GridItem.identifier,
            // 网格支持 ⌘ 点击切换、⇧ 点击连选，用于批量移到废纸篓。
            allowsMultipleSelection: true
        )
        collectionView.register(
            GridSectionHeaderView.self,
            forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
            withIdentifier: Self.sectionHeaderIdentifier
        )
        collectionView.onMagnify = { [weak self] amount in
            self?.handleMagnify(amount)
        }
        // Return / Esc 由 ViewCommandRouter 处理；方向键在路由确保焦点后
        // 只在这里处理一次，避免同一次按键被路由和 keyDown 各移动一遍。
        collectionView.onKeyDown = { [weak self] event in
            guard let self else { return false }
            let blocked: NSEvent.ModifierFlags = [.command, .control, .option]
            guard event.modifierFlags.intersection(blocked).isEmpty else { return false }
            switch event.keyCode {
            case KeyCode.leftArrow:
                self.moveSelection(direction: .left)
            case KeyCode.rightArrow:
                self.moveSelection(direction: .right)
            case KeyCode.downArrow:
                self.moveSelection(direction: .down)
            case KeyCode.upArrow:
                self.moveSelection(direction: .up)
            default:
                return false
            }
            return true
        }
        collectionView.onMouseDown = { [weak self] event in
            guard let self else { return false }
            // 记录按下命中的项：多选时 `didSelectItemsAt` 拿不到“哪一张被点中”，
            // 由这里告诉基类哪张是主项（画面同步与右键菜单都用它）。
            let point = self.collectionView.convert(event.locationInWindow, from: nil)
            let hitIndex = self.collectionView.indexPathForItem(at: point)
                .flatMap { self.flatIndex(for: $0) }
            self.pendingClickIndex = hitIndex

            let extend = event.modifierFlags.contains(.command)
                || event.modifierFlags.contains(.shift)
            if !extend, let hitIndex {
                // 普通单击：和访达一致，先折叠成单选再交给 AppKit。
                // 点击已选项不会触发 didSelect，所以只能在按下时处理；
                // 折叠后画面也要跟着切，否则主项与显示会分叉。
                let collapsed = self.collapseSelection(to: hitIndex)
                self.pendingClickIndex = hitIndex
                if collapsed {
                    self.onSelectImage?(self.images[hitIndex])
                }
            }

            guard event.clickCount == 2, let index = hitIndex else { return false }
            self.open(index: index)
            return true
        }
        collectionView.onSelectAll = { [weak self] in
            self?.selectAllImages() ?? false
        }

        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.wantsLayer = true
        scrollView.layer?.masksToBounds = true
        scrollView.contentView.wantsLayer = true
        scrollView.contentView.layer?.masksToBounds = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        hintLabel.isHidden = true
        view.addSubview(hintLabel)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 22),
            header.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -22),

            controls.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
            controls.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 22),
            controls.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -22),

            scrollView.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            hintLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            hintLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            hintLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32),
            hintLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -32)
        ])

        showPlaceholder(L10n.t("打开一个文件夹开始", "Open a folder to begin"))
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        updateLayoutMetrics()
        startDateResolutionIfNeeded()
        revealPendingSelectionIfPossible()
    }

    // MARK: - 数据入口

    var currentSortKey: GridSortKey { sortKey }
    var currentSortAscending: Bool { sortAscending }

    /// 当前目录的直接图片；`selected` 通常是当前单张视图里的那张。
    func configure(
        folderName: String?,
        folderURL: URL? = nil,
        images: [ImageItem],
        selected: ImageItem?,
        emptyHint: String
    ) {
        let newFolderKey = folderURL?.standardizedFileURL.path ?? (folderName ?? "")
        // 同目录刷新（FSEvents 增删、文件操作后重扫）保留筛选词；
        // 只有真正切换目录时才清空，避免后台刷新把用户正在看的筛选结果重置。
        let folderChanged = newFolderKey != currentFolderKey
        currentFolderKey = newFolderKey
        titleLabel.stringValue = folderName.flatMap { $0.isEmpty ? nil : $0 }
            ?? L10n.t("网格", "Grid")

        let hasImages = !images.isEmpty
        folderEmptyHint = emptyHint
        if folderChanged {
            filterWorkItem?.cancel()
            filterWorkItem = nil
            filterQuery = ""
            filterField.stringValue = ""
        }
        filterField.isEnabled = hasImages
        groupingControl.isEnabled = hasImages
        groupDatePopup.selectItem(at: groupDateSource.rawValue)
        groupDatePopup.toolTip = groupDateSource.toolTip
        sortPopup.isEnabled = hasImages
        directionButton.isEnabled = hasImages

        latestImages = images
        noteImagesChanged()
        updateGroupDateControlAvailability()
        lastSelectedItem = selected
        updateSubtitle()
        groupingToken &+= 1
        dateRequestToken &+= 1
        dateResolutionInFlight = false
        datesResolved = false
        guard hasImages else {
            latestDates = [:]
            orderedImages = []
            clearImages()
            updateEmptyState()
            updateLayoutMetrics()
            return
        }

        // 平铺模式先用文件时间排序，不读取 EXIF；年/月模式先用修改时间
        // 即时分组，再异步补拍摄时间，避免大目录首次打开风火轮。
        // 已缓存的日期同步合并，切回大目录时不会再先按修改时间跳一下。
        latestDates = provisionalDates(for: images)
        datesResolved = false
        mergeCachedDates()
        noteGroupingInputsChanged()
        applyOrderedImages(filteredImages, captureDates: latestDates, selected: selected)
        startDateResolutionIfNeeded()
    }

    /// 没有打开文件夹 / 正在扫描等占位状态。
    func showPlaceholder(_ text: String, folderName: String? = nil) {
        titleLabel.stringValue = folderName.flatMap { $0.isEmpty ? nil : $0 }
            ?? L10n.t("网格", "Grid")
        subtitleLabel.stringValue = ""
        scrollView.isHidden = true
        hintLabel.text = text
        hintLabel.isHidden = false
        groupingControl.isEnabled = false
        sortPopup.isEnabled = false
        directionButton.isEnabled = false
        filterField.isEnabled = false
        revealAfterLayout = false
        groupingToken &+= 1
        dateRequestToken &+= 1
        datesResolved = false
        dateResolutionInFlight = false
        latestImages = []
        latestDates = [:]
        noteImagesChanged()
        noteGroupingInputsChanged()
        updateGroupDateControlAvailability()
        orderedImages = []
        filterWorkItem?.cancel()
        filterWorkItem = nil
        filterQuery = ""
        filterField.stringValue = ""
        collapsedGroupKeys = []

        clearImages()
        updateLayoutMetrics()
    }

    @objc private func filterChanged() {
        filterQuery = filterField.stringValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
        noteGroupingInputsChanged()
        // 连续键入只算最后一次，避免每个字符都重排 + reload 整个网格。
        filterWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.applyFilter()
        }
        filterWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
        updateSubtitle()
    }

    private func applyFilter() {
        let selected = currentItem ?? lastSelectedItem
        lastSelectedItem = selected
        scheduleOrderedImages(filteredImages, captureDates: latestDates)
        startDateResolutionIfNeeded()
    }

    /// 筛选结果按 (筛选词, 图片列表版本) 记忆化：一次变更只过滤一遍。
    private var filteredImages: [ImageItem] {
        if let cached = filteredCache,
           cached.query == filterQuery,
           cached.imagesVersion == imagesVersion {
            return cached.items
        }
        let items: [ImageItem]
        if filterQuery.isEmpty {
            items = latestImages
        } else {
            items = latestImages.filter {
                $0.displayPath.localizedCaseInsensitiveContains(filterQuery)
                    || $0.url.lastPathComponent.localizedCaseInsensitiveContains(filterQuery)
            }
        }
        filteredCache = (filterQuery, imagesVersion, items)
        return items
    }

    private func noteImagesChanged() {
        imagesVersion &+= 1
        groupingVersion &+= 1
    }

    private func noteGroupingInputsChanged() {
        groupingVersion &+= 1
    }

    private func updateSubtitle() {
        let total = latestImages.count
        let filtered = filteredImages.count
        let countText: String
        if filterQuery.isEmpty {
            countText = total > 0
                ? L10n.t("\(total) 张", "\(total) photos")
                : ""
        } else {
            countText = L10n.t(
                "\(filtered)/\(total) 张 · 筛选",
                "\(filtered)/\(total) photos · filtered"
            )
        }
        let dateStatus = needsCaptureDates && !datesResolved
            ? L10n.t(" · 读取拍摄时间…", " · reading capture dates…")
            : ""
        subtitleLabel.stringValue = countText.isEmpty
            ? ""
            : "\(countText)\(dateStatus)\(L10n.t(" · 双击打开", " · double-click to open"))"
    }

    private func updateEmptyState() {
        let visible = !filteredImages.isEmpty
        scrollView.isHidden = !visible
        hintLabel.isHidden = visible
        guard !visible else {
            hintLabel.text = ""
            return
        }
        hintLabel.text = latestImages.isEmpty
            ? folderEmptyHint
            : L10n.t("没有匹配的图像", "No matching photos")
    }

    // MARK: - 排序 / 日期分组 / 缩放

    @objc private func groupingChanged() {
        let granularity = GridGroupGranularity(
            rawValue: groupingControl.selectedSegment
        ) ?? .all
        setGranularity(granularity)
    }

    @objc private func groupDateChanged() {
        let source = GridGroupDateSource(
            rawValue: groupDatePopup.indexOfSelectedItem
        ) ?? .captureDate
        setGroupDateSource(source)
    }

    /// 网格头部和单张模式共用同一个排序入口；偏好同步持久化。
    func setSort(key: GridSortKey, ascending: Bool) {
        let changed = sortKey != key || sortAscending != ascending
        sortKey = key
        sortAscending = ascending
        ViewPreferences.gridSort = key
        ViewPreferences.gridSortAscending = ascending
        sortPopup.selectItem(at: key.rawValue)
        updateDirectionButton()
        updateGroupDateControlAvailability()
        mergeCachedDates()
        scheduleOrderedImages(filteredImages, captureDates: latestDates)
        startDateResolutionIfNeeded()
        if changed {
            onSortChange?(key, ascending)
        }
    }

    @objc private func sortChanged() {
        let key = GridSortKey(rawValue: sortPopup.indexOfSelectedItem) ?? .name
        setSort(key: key, ascending: sortAscending)
    }

    @objc private func sortDirectionChanged() {
        setSort(key: sortKey, ascending: !sortAscending)
    }

    private func updateDirectionButton() {
        directionButton.title = sortAscending ? "↑" : "↓"
        directionButton.toolTip = sortAscending
            ? L10n.t("当前升序，点击切换为降序", "Ascending; click for descending")
            : L10n.t("当前降序，点击切换为升序", "Descending; click for ascending")
    }

    private func handleMagnify(_ amount: CGFloat) {
        guard !latestImages.isEmpty else { return }
        magnifyAccumulator += amount
        if magnifyAccumulator > 0.12 {
            magnifyAccumulator = 0
            switch groupGranularity {
            case .all: setGranularity(.year)
            case .year: setGranularity(.month)
            case .month: break
            }
        } else if magnifyAccumulator < -0.12 {
            magnifyAccumulator = 0
            switch groupGranularity {
            case .month: setGranularity(.year)
            case .year: setGranularity(.all)
            case .all: break
            }
        }
    }

    private func setGranularity(_ granularity: GridGroupGranularity) {
        guard granularity != groupGranularity else { return }
        groupGranularity = granularity
        groupingControl.selectedSegment = granularity.rawValue
        updateGroupDateControlAvailability()
        ViewPreferences.gridGranularity = granularity
        mergeCachedDates()
        scheduleOrderedImages(filteredImages, captureDates: latestDates)
        startDateResolutionIfNeeded()
    }

    private func setGroupDateSource(_ source: GridGroupDateSource) {
        guard source != groupDateSource else { return }
        groupDateSource = source
        groupDatePopup.selectItem(at: source.rawValue)
        groupDatePopup.toolTip = source.toolTip
        ViewPreferences.gridGroupDateSource = source
        mergeCachedDates()
        scheduleOrderedImages(filteredImages, captureDates: latestDates)
        startDateResolutionIfNeeded()
    }

    private var effectiveGroupDateSource: GridGroupDateSource {
        sortKey.groupingDateSource ?? groupDateSource
    }

    private func updateGroupDateControlAvailability() {
        let hidden = sortKey.groupingDateSource != nil || groupGranularity == .all
        groupDateLabel.isHidden = hidden
        groupDatePopup.isHidden = hidden
        groupDatePopup.isEnabled = !hidden && !latestImages.isEmpty
    }

    var needsCaptureDates: Bool {
        (groupGranularity != .all && effectiveGroupDateSource == .captureDate)
            || sortKey == .captureDate
    }

    private func startDateResolutionIfNeeded() {
        guard needsCaptureDates,
              !datesResolved,
              !dateResolutionInFlight,
              !latestImages.isEmpty,
              // 单张模式下也要为「拍摄日期」排序解析日期；分组用的日期
              // 仍等网格可见后再读，避免只想浏览单张时做额外工作。
              sortKey == .captureDate || (!filteredImages.isEmpty && !view.isHidden),
              view.window != nil
        else { return }

        dateResolutionInFlight = true
        dateRequestToken &+= 1
        let token = dateRequestToken
        let images = latestImages
        PhotoDateResolver.shared.resolve(items: images) { [weak self] dates in
            guard let self, self.dateRequestToken == token else { return }
            self.dateResolutionInFlight = false
            self.datesResolved = true
            self.latestDates = dates
            self.noteGroupingInputsChanged()
            self.scheduleOrderedImages(self.filteredImages, captureDates: dates)
        }
    }

    private struct PreparedOrder {
        let ordered: [ImageItem]
        let unfilteredOrdered: [ImageItem]?
        let fullSections: [ThumbnailSection]
        let cacheKey: String
        let groupingVersion: Int
        let granularity: GridGroupGranularity
    }

    /// 大目录把排序与分组放到后台，主线程只应用结果；小目录保持同步，避免异步闪烁。
    private func scheduleOrderedImages(
        _ images: [ImageItem],
        captureDates: [String: Date]
    ) {
        if images.isEmpty || images.count <= Self.backgroundOrderingThreshold {
            applyOrderedImages(
                images,
                captureDates: captureDates,
                selected: currentItem ?? lastSelectedItem
            )
            return
        }

        orderingToken &+= 1
        let token = orderingToken
        let latestImages = self.latestImages
        let latestDates = self.latestDates
        let sortKey = self.sortKey
        let sortAscending = self.sortAscending
        let granularity = groupGranularity
        let groupDateSource = effectiveGroupDateSource
        let filterQuery = self.filterQuery
        let folderKey = currentFolderKey
        let groupingVersion = self.groupingVersion

        orderingQueue.async { [weak self] in
            let prepared = Self.prepareOrder(
                images: images,
                captureDates: captureDates,
                latestImages: latestImages,
                latestDates: latestDates,
                sortKey: sortKey,
                sortAscending: sortAscending,
                granularity: granularity,
                groupDateSource: groupDateSource,
                filterQuery: filterQuery,
                folderKey: folderKey,
                groupingVersion: groupingVersion
            )
            DispatchQueue.main.async {
                guard let self, token == self.orderingToken else { return }
                self.applyPreparedOrder(
                    prepared,
                    selected: self.currentItem ?? self.lastSelectedItem
                )
            }
        }
    }

    private static func prepareOrder(
        images: [ImageItem],
        captureDates: [String: Date],
        latestImages: [ImageItem],
        latestDates: [String: Date],
        sortKey: GridSortKey,
        sortAscending: Bool,
        granularity: GridGroupGranularity,
        groupDateSource: GridGroupDateSource,
        filterQuery: String,
        folderKey: String,
        groupingVersion: Int
    ) -> PreparedOrder {
        // 排序只做一次：筛选后的列表排好序后同时用于分组和发布。
        let ordered = GridSorting.sorted(
            images,
            dates: captureDates,
            key: sortKey,
            ascending: sortAscending
        )
        // 有筛选时胶片条仍按全量图片排序，后台一并算好。
        let unfilteredOrdered = filterQuery.isEmpty
            ? nil
            : GridSorting.sorted(
                latestImages,
                dates: latestDates,
                key: sortKey,
                ascending: sortAscending
            )

        let fullSections: [ThumbnailSection]
        if granularity == .all {
            fullSections = [ThumbnailSection(title: "", images: ordered)]
        } else {
            let groups = GridGrouping.groups(
                sortedItems: ordered,
                groupDates: groupingDates(
                    from: images,
                    captureDates: captureDates,
                    source: groupDateSource
                ),
                granularity: granularity,
                sortAscending: sortAscending
            )
            fullSections = groups.map { group in
                ThumbnailSection(
                    title: group.title,
                    images: group.images,
                    totalCount: group.images.count,
                    isCollapsed: false,
                    groupKey: group.key
                )
            }
        }

        return PreparedOrder(
            ordered: ordered,
            unfilteredOrdered: unfilteredOrdered,
            fullSections: fullSections,
            cacheKey: groupingCacheKey(
                folderKey: folderKey,
                granularity: granularity,
                groupDateSource: groupDateSource,
                sortKey: sortKey,
                ascending: sortAscending,
                filterQuery: filterQuery
            ),
            groupingVersion: groupingVersion,
            granularity: granularity
        )
    }

    /// 同步应用：初始加载与小目录使用；同时让所有在途后台结果失效。
    private func applyOrderedImages(
        _ images: [ImageItem],
        captureDates: [String: Date],
        selected: ImageItem?
    ) {
        orderingToken &+= 1
        if images.isEmpty {
            if filterQuery.isEmpty, !orderedImages.isEmpty {
                orderedImages = []
                onOrderedImagesChange?([])
            }
            setSections([])
            updateEmptyState()
            updateLayoutMetrics()
            applySelection(nil)
            revealAfterLayout = false
            return
        }

        let prepared = Self.prepareOrder(
            images: images,
            captureDates: captureDates,
            latestImages: latestImages,
            latestDates: latestDates,
            sortKey: sortKey,
            sortAscending: sortAscending,
            granularity: groupGranularity,
            groupDateSource: effectiveGroupDateSource,
            filterQuery: filterQuery,
            folderKey: currentFolderKey,
            groupingVersion: groupingVersion
        )
        applyPreparedOrder(prepared, selected: selected)
    }

    private func applyPreparedOrder(_ prepared: PreparedOrder, selected: ImageItem?) {
        let ordered = prepared.unfilteredOrdered ?? prepared.ordered
        if ordered != orderedImages {
            orderedImages = ordered
            onOrderedImagesChange?(ordered)
        }
        groupingCache[prepared.cacheKey] = CachedGrouping(
            version: prepared.groupingVersion,
            sections: prepared.fullSections
        )
        touchGroupingCache(prepared.cacheKey)
        applySections(
            prepared.fullSections,
            granularity: prepared.granularity,
            selected: selected
        )
    }

    private func applySections(
        _ fullSections: [ThumbnailSection],
        granularity: GridGroupGranularity,
        selected: ImageItem?
    ) {
        flowLayout.headerReferenceSize = granularity == .all
            ? .zero
            : NSSize(width: 0, height: Self.sectionHeaderHeight)
        flowLayout.invalidateLayout()
        let sections = fullSections.map { section in
            let collapsed = section.groupKey.map(collapsedGroupKeys.contains) ?? false
            return ThumbnailSection(
                title: section.title,
                images: collapsed ? [] : section.images,
                totalCount: section.totalCount,
                isCollapsed: collapsed,
                groupKey: section.groupKey
            )
        }
        setSections(sections)

        updateSubtitle()
        updateEmptyState()
        updateLayoutMetrics()
        applySelection(selected)
        if selected != nil {
            revealAfterLayout = true
            revealPendingSelectionIfPossible()
        } else {
            revealAfterLayout = false
        }
    }

    private static func groupingDates(
        from images: [ImageItem],
        captureDates: [String: Date],
        source: GridGroupDateSource
    ) -> [String: Date] {
        switch source {
        case .captureDate:
            return captureDates
        case .modificationDate:
            var result: [String: Date] = [:]
            for item in images {
                if let date = item.modificationDate {
                    result[item.cacheKey] = date
                }
            }
            return result
        case .creationDate:
            var result: [String: Date] = [:]
            for item in images {
                if let date = item.creationDate {
                    result[item.cacheKey] = date
                }
            }
            return result
        }
    }

    private static func groupingCacheKey(
        folderKey: String,
        granularity: GridGroupGranularity,
        groupDateSource: GridGroupDateSource,
        sortKey: GridSortKey,
        ascending: Bool,
        filterQuery: String
    ) -> String {
        "\(folderKey)|\(granularity.rawValue)|\(groupDateSource.rawValue)|\(sortKey.rawValue)|\(ascending)|\(filterQuery)"
    }

    private func currentGroupingCacheKey() -> String {
        Self.groupingCacheKey(
            folderKey: currentFolderKey,
            granularity: groupGranularity,
            groupDateSource: effectiveGroupDateSource,
            sortKey: sortKey,
            ascending: sortAscending,
            filterQuery: filterQuery
        )
    }

    private func touchGroupingCache(_ key: String) {
        groupingCacheOrder.removeAll { $0 == key }
        groupingCacheOrder.append(key)
        while groupingCacheOrder.count > groupingCacheLimit {
            let oldest = groupingCacheOrder.removeFirst()
            groupingCache.removeValue(forKey: oldest)
        }
    }

    private func toggleSection(at index: Int) {
        guard groupGranularity != .all,
              sections.indices.contains(index),
              let key = sections[index].groupKey
        else { return }

        if collapsedGroupKeys.contains(key) {
            collapsedGroupKeys.remove(key)
        } else {
            collapsedGroupKeys.insert(key)
        }
        // 折叠只改变可见单元格：命中分组缓存时直接套用，不再重新排序。
        if let cached = groupingCache[currentGroupingCacheKey()],
           cached.version == groupingVersion {
            applySections(
                cached.sections,
                granularity: groupGranularity,
                selected: currentItem ?? lastSelectedItem
            )
            return
        }
        scheduleOrderedImages(filteredImages, captureDates: latestDates)
    }

    private func provisionalDates(for images: [ImageItem]) -> [String: Date] {
        var result: [String: Date] = [:]
        for item in images {
            if let date = item.modificationDate {
                result[item.cacheKey] = date
            }
        }
        return result
    }

    /// 只同步查缓存，不碰文件；全命中时无需再显示“读取拍摄时间…”。
    private func mergeCachedDates() {
        guard needsCaptureDates, !datesResolved else { return }
        let cached = PhotoDateResolver.shared.cachedDates(for: latestImages)
        guard !cached.isEmpty else { return }
        latestDates.merge(cached) { _, cachedDate in cachedDate }
        noteGroupingInputsChanged()
        datesResolved = latestImages.allSatisfy {
            cached[$0.cacheKey] != nil
        }
    }

    #if DEBUG
    func debugMove(_ direction: String) {
        switch direction {
        case "up": moveSelection(direction: .up)
        case "down": moveSelection(direction: .down)
        case "left": moveSelection(direction: .left)
        case "right": moveSelection(direction: .right)
        default: break
        }
    }

    /// 调试用：只渲染网格层。窗口内容截图在暗色下会被已移除的 Metal
    /// 视图残留层污染，网格自身的亮/暗验收走这个入口。
    func debugCapture(to path: String) {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: path))
        NSLog("[HDRViewer] grid snapshot \(path) frame=\(view.frame) hidden=\(view.isHidden)")
    }
    #endif

    /// 从隐藏状态切回网格时强制重绘：视图隐藏期间 AppKit 可能没有为
    /// 它建立最新的 backing store，仅把 isHidden 改回 false 会留下一块黑区。
    func refreshDisplay() {
        view.needsDisplay = true
        scrollView.needsDisplay = true
        collectionView.needsDisplay = true
        startDateResolutionIfNeeded()
    }

    func focusFilter() {
        guard filterField.isEnabled else { return }
        view.window?.makeFirstResponder(filterField)
    }

    func setBottomOverlayInset(_ inset: CGFloat) {
        let inset = max(0, inset)
        guard abs(bottomOverlayInset - inset) > 0.5 else { return }
        bottomOverlayInset = inset
        updateLayoutMetrics()
        revealCurrentSelection()
    }

    // MARK: - 选中与键盘

    override var scrollPositionForSelection: NSCollectionView.ScrollPosition { [] }

    override func revealSelection(_ index: Int) {
        revealAfterLayout = true
        revealPendingSelectionIfPossible()
    }

    override func prepareForFocus() {
        // 选中项变化时 select(index:) 会登记 revealAfterLayout；这里只消费待处理的定位，
        // 用户自己滚动过的网格位置在进出单图后保持不变。
        revealPendingSelectionIfPossible()
    }

    /// zen / 切换视图会改变列数和滚动范围，等布局落定后再把选中格滚回视野。
    func revealCurrentSelection() {
        guard collectionView.selectionIndexPaths.first != nil else { return }
        revealAfterLayout = true
        revealPendingSelectionIfPossible()
    }

    private func revealPendingSelectionIfPossible() {
        guard revealAfterLayout,
              let index = currentFlatIndex,
              !view.isHidden,
              view.window != nil,
              scrollView.contentView.bounds.height > 0
        else { return }

        if reveal(index: index) {
            revealAfterLayout = false
        }
    }

    /// `selectItems` / `scrollToItems` 的 scrollPosition 在手动管理 frame 的
    /// collection view 上不生效，直接按布局属性滚动 clip，并预留底部悬浮
    /// 胶片条的高度，避免选中格滚到它后面。
    @discardableResult
    private func reveal(index: Int) -> Bool {
        guard let indexPath = indexPath(forFlatIndex: index),
              let attrs = collectionView.layoutAttributesForItem(at: indexPath)
        else { return false }

        let clip = scrollView.contentView
        guard clip.bounds.height > 0, collectionView.bounds.width > 0 else { return false }
        let currentY = clip.bounds.origin.y
        let targetY = GridLayout.scrollOffset(
            itemFrame: attrs.frame,
            currentOffset: currentY,
            viewportHeight: clip.bounds.height,
            contentHeight: collectionView.bounds.height,
            bottomInset: bottomOverlayInset
        )
        guard abs(targetY - currentY) > 0.5 else { return true }
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: targetY))
        scrollView.reflectScrolledClipView(clip)
        return true
    }

    func moveSelection(direction: GridDirection) {
        let current = currentFlatIndex
        guard let current else {
            if !images.isEmpty { select(index: 0, notify: true) }
            return
        }
        let target: Int?
        if groupGranularity == .all {
            target = GridLayout.targetIndex(
                from: current,
                direction: direction,
                count: images.count,
                columns: currentColumns
            )
        } else {
            // 分组后每个 section 独立成行，不能再按扁平列表加减列数。
            target = GridLayout.targetIndexInSections(
                from: current,
                direction: direction,
                sectionCounts: sections.map(\.images.count),
                columns: currentColumns
            )
        }
        guard let target else { return }
        select(index: target, notify: true)
    }

    private func open(index: Int) {
        guard index >= 0, index < images.count else { return }
        select(index: index, notify: false)
        onOpenImage?(images[index])
    }

    /// ⌘A：全选当前网格里可见的图片（分组时只含展开的组）。
    private func selectAllImages() -> Bool {
        guard !images.isEmpty else { return false }
        selectAllItems()
        return true
    }

    // MARK: - 布局

    private func updateLayoutMetrics() {
        let width = scrollView.contentView.bounds.width
        guard width > 0 else { return }

        let minItemWidth: CGFloat = groupGranularity == .year ? 110 : 160
        let maxItemWidth: CGFloat = groupGranularity == .year ? 190 : 300
        let columns = GridLayout.columns(
            forWidth: width,
            minItemWidth: minItemWidth
        )
        let itemSize = GridLayout.itemSize(
            forWidth: width,
            minItemWidth: minItemWidth,
            maxItemWidth: maxItemWidth
        )
        currentColumns = columns
        if abs(flowLayout.itemSize.width - itemSize.width) > 0.5
            || abs(flowLayout.itemSize.height - itemSize.height) > 0.5 {
            flowLayout.itemSize = itemSize
            flowLayout.invalidateLayout()
        }

        if abs(flowLayout.sectionInset.bottom - 20) > 0.5 {
            flowLayout.sectionInset.bottom = 20
            flowLayout.invalidateLayout()
        }

        updateCollectionFrame(width: width)
    }

    private func updateCollectionFrame(width: CGFloat) {
        guard width > 0 else { return }
        let viewportHeight = scrollView.contentView.bounds.height

        // flow layout 自己算 section header 与多个 section 的行高；先给一个
        // 足够高的临时 frame，读取 contentSize 后再按真实内容收缩。
        let provisionalHeight = max(viewportHeight, 1)
        if collectionView.frame.width != width
            || collectionView.frame.height < provisionalHeight {
            collectionView.frame = NSRect(
                x: 0,
                y: 0,
                width: width,
                height: provisionalHeight
            )
        }
        flowLayout.invalidateLayout()
        collectionView.layoutSubtreeIfNeeded()
        var height = flowLayout.collectionViewContentSize.height
        if height <= 0 {
            height = fallbackContentHeight()
        }
        height = max(height + bottomOverlayInset, viewportHeight)
        let target = NSRect(x: 0, y: 0, width: width, height: height)
        if collectionView.frame != target {
            collectionView.frame = target
        }
    }

    private func fallbackContentHeight() -> CGFloat {
        var result = flowLayout.sectionInset.top + flowLayout.sectionInset.bottom
        for section in sections {
            let rows = (section.images.count + currentColumns - 1) / currentColumns
            result += Self.sectionHeaderHeight
            result += CGFloat(rows) * flowLayout.itemSize.height
            result += CGFloat(max(0, rows - 1)) * flowLayout.minimumLineSpacing
        }
        return result
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
        at indexPath: IndexPath
    ) -> NSView {
        guard kind == NSCollectionView.elementKindSectionHeader,
              sections.indices.contains(indexPath.section)
        else { return NSView(frame: .zero) }

        let header = collectionView.makeSupplementaryView(
            ofKind: kind,
            withIdentifier: Self.sectionHeaderIdentifier,
            for: indexPath
        )
        guard let header = header as? GridSectionHeaderView else { return header }
        let section = sections[indexPath.section]
        header.configure(
            title: section.title,
            count: section.totalCount,
            collapsed: section.isCollapsed
        )
        header.onToggle = { [weak self] in
            self?.toggleSection(at: indexPath.section)
        }
        return header
    }
}

// MARK: - 单元格

private final class GridItem: ThumbnailBrowserItem {
    static let identifier = NSUserInterfaceItemIdentifier("GridItem")

    private let titleLabel = NSTextField(labelWithString: "")

    override var thumbnailPixelSize: CGFloat { 400 }

    override func loadView() {
        let container = GridCellView()
        container.onContextMenu = { [weak self] event in
            self?.onContextMenu?(event)
        }
        view = container

        thumbnailView.imageScaling = .scaleProportionallyUpOrDown
        thumbnailView.imageAlignment = .alignCenter
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(thumbnailView)

        titleLabel.font = .systemFont(ofSize: 11)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(titleLabel)

        NSLayoutConstraint.activate([
            thumbnailView.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            thumbnailView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            thumbnailView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
            thumbnailView.bottomAnchor.constraint(equalTo: titleLabel.topAnchor, constant: -4),

            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            titleLabel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6),
            titleLabel.heightAnchor.constraint(equalToConstant: 14)
        ])
    }

    override var isSelected: Bool {
        didSet { (view as? GridCellView)?.setSelected(isSelected) }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        titleLabel.stringValue = ""
    }

    override func configure(
        with item: ImageItem,
        provider: ThumbnailProvider,
        rotationQuarterTurns: Int = 0
    ) {
        titleLabel.stringValue = item.url.lastPathComponent
        view.toolTip = item.url.path
        super.configure(
            with: item,
            provider: provider,
            rotationQuarterTurns: rotationQuarterTurns
        )
    }
}

private final class GridSectionHeaderView: NSView {
    private let toggleButton = NSButton()
    private let countLabel = NSTextField(labelWithString: "")
    var onToggle: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        toggleButton.isBordered = false
        toggleButton.bezelStyle = .inline
        toggleButton.alignment = .left
        toggleButton.contentTintColor = .secondaryLabelColor
        toggleButton.target = self
        toggleButton.action = #selector(toggle)
        toggleButton.translatesAutoresizingMaskIntoConstraints = false

        countLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        countLabel.textColor = .tertiaryLabelColor
        countLabel.alignment = .right
        countLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(toggleButton)
        addSubview(countLabel)
        NSLayoutConstraint.activate([
            toggleButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            toggleButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            toggleButton.trailingAnchor.constraint(lessThanOrEqualTo: countLabel.leadingAnchor, constant: -12),

            countLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            countLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        updateBackground()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    func configure(title: String, count: Int, collapsed: Bool) {
        let marker = collapsed ? "▸" : "▾"
        toggleButton.attributedTitle = NSAttributedString(
            string: "\(marker)  \(title)",
            attributes: [
                .font: NSFont.systemFont(ofSize: 14, weight: .semibold),
                .foregroundColor: NSColor.labelColor
            ]
        )
        countLabel.stringValue = L10n.photos(count)
        toggleButton.toolTip = collapsed
            ? L10n.t("展开此组", "Expand group")
            : L10n.t("折叠此组", "Collapse group")
        toggleButton.setAccessibilityLabel(
            "\(title)，\(countLabel.stringValue)，\(toggleButton.toolTip ?? "")"
        )
    }

    @objc private func toggle() {
        onToggle?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    private func updateBackground() {
        layer?.backgroundColor = Theme.window.cgColor
    }
}

private final class GridCellView: NSView {
    var onContextMenu: ((NSEvent) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        onContextMenu?(event)
    }

    private var selected = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    func setSelected(_ selected: Bool) {
        guard self.selected != selected else { return }
        self.selected = selected
        updateAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        layer?.backgroundColor = (selected
            ? Theme.selectionFill.withAlphaComponent(0.18)
            : Theme.thumbnailFill).cgColor
        layer?.borderWidth = selected ? 2 : 0
        layer?.borderColor = selected ? Theme.accent.cgColor : nil
    }
}
