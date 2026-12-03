import AppKit

/// 右侧容器：预览铺满，胶片条以悬浮胶囊叠在底部。
///
/// 胶片条可折叠、可隐藏；折叠与隐藏状态写入 UserDefaults。
final class ContentContainerViewController: NSViewController {
    static let defaultFilmstripHeight: CGFloat = 112
    static let collapsedHeight: CGFloat = 28
    private static let hiddenKey = "HDRViewer.FilmstripHidden"
    /// 浮动胶片条距底边、左右边与内容的间距。
    private static let bottomInset: CGFloat = 16
    private static let sideInset: CGFloat = 16
    private static let overlayGap: CGFloat = 8

    private let imageViewController: ImageViewController
    private let filmstripViewController: FilmstripViewController
    private let gridViewController: GridViewController

    private var filmstripHeightConstraint: NSLayoutConstraint!
    private var imageViewConstraints: [NSLayoutConstraint] = []
    private var viewMode: ViewPreferences.ViewMode = .loupe
    /// 禅模式等沉浸场景让预览铺到窗口顶边，由透明标题栏覆盖，
    /// 而不是从安全区（标题栏 / 工具栏下方）开始留一条空白。
    private var isImageFullBleed = false

    /// 胶片条可见性/高度变化后回调（隐藏、折叠、目录无图都会走到），
    /// 工具栏开关按钮用它同步图标与可用状态。
    var onLayoutChange: (() -> Void)?

    /// 当前目录有没有直接图片；没有时整条隐藏，把空间让给预览。
    private(set) var isFilmstripAvailable = true
    private(set) var isFilmstripCollapsed = false
    private(set) var isFilmstripHidden = false

    private var storedHeight: CGFloat = defaultFilmstripHeight

    init(
        imageViewController: ImageViewController,
        filmstripViewController: FilmstripViewController,
        gridViewController: GridViewController
    ) {
        self.imageViewController = imageViewController
        self.filmstripViewController = filmstripViewController
        self.gridViewController = gridViewController
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    override func loadView() {
        view = ThemedBackgroundView()
        view.wantsLayer = true

        isFilmstripHidden = UserDefaults.standard.bool(forKey: Self.hiddenKey)

        addChild(imageViewController)
        addChild(gridViewController)
        addChild(filmstripViewController)

        let imageView = imageViewController.view
        imageView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(imageView)

        // 网格铺在预览之上、胶片条之下；胶片条在两种模式下都保留。
        let gridView = gridViewController.view
        gridView.translatesAutoresizingMaskIntoConstraints = false
        gridView.isHidden = true
        view.addSubview(gridView)

        let filmstripView = filmstripViewController.view
        filmstripView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(filmstripView)

        filmstripHeightConstraint = filmstripView.heightAnchor.constraint(
            equalToConstant: effectiveHeight()
        )

        // 工具栏是悬浮的：预览默认从安全区下方开始，侧栏/检查器仍保持全高。
        imageViewConstraints = makeImageViewConstraints()

        NSLayoutConstraint.activate(imageViewConstraints + [
            gridView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            gridView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            gridView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            gridView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            // 悬浮胶片条：图像从玻璃后面透出。
            filmstripView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Self.sideInset),
            filmstripView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Self.sideInset),
            filmstripView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -Self.bottomInset),
            filmstripHeightConstraint
        ])

        filmstripView.isHidden = !isFilmstripAvailable || isFilmstripHidden

        filmstripViewController.onToggleCollapse = { [weak self] in
            self?.toggleFilmstrip()
        }
        updateOverlayInset()
    }

    private func effectiveHeight() -> CGFloat {
        if !isFilmstripAvailable || isFilmstripHidden { return 0 }
        if isFilmstripCollapsed { return Self.collapsedHeight }
        return storedHeight
    }

    private func makeImageViewConstraints() -> [NSLayoutConstraint] {
        let imageView = imageViewController.view
        let top = isImageFullBleed
            ? imageView.topAnchor.constraint(equalTo: view.topAnchor)
            : imageView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor)
        return [
            top,
            imageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ]
    }

    /// 沉浸模式：预览顶边贴窗口顶部，画面铺到透明标题栏下面。
    /// 网格模式不生效，切回单张时按当前状态重建约束。
    func setImageFullBleed(_ fullBleed: Bool) {
        guard isImageFullBleed != fullBleed else { return }
        isImageFullBleed = fullBleed
        guard imageViewController.view.superview != nil else { return }
        NSLayoutConstraint.deactivate(imageViewConstraints)
        imageViewConstraints = makeImageViewConstraints()
        NSLayoutConstraint.activate(imageViewConstraints)
    }

    /// 播放条 / HUD 需要让出的底部空间。
    private var overlayInset: CGFloat {
        guard isFilmstripAvailable, !isFilmstripHidden else { return 0 }
        return effectiveHeight() + Self.bottomInset + Self.overlayGap
    }

    private func updateOverlayInset() {
        let inset = overlayInset
        imageViewController.setBottomOverlayInset(inset)
        gridViewController.setBottomOverlayInset(inset)
    }

    /// 切换中间画布的浏览模式：网格时隐藏 Metal 预览，网格的滚动内容
    /// 仍然为底部悬浮胶片条留出空间。
    func setViewMode(_ mode: ViewPreferences.ViewMode) {
        guard viewMode != mode else { return }
        viewMode = mode
        let showsGrid = mode == .grid
        gridViewController.view.isHidden = !showsGrid
        if showsGrid {
            // 网格模式下把 Metal 预览整个移出视图树：仅 isHidden 时
            // CAMetalLayer 仍可能留在窗口合成层里，深色外观下会盖住网格。
            NSLayoutConstraint.deactivate(imageViewConstraints)
            imageViewController.view.removeFromSuperview()
            gridViewController.setBottomOverlayInset(overlayInset)
            gridViewController.refreshDisplay()
            view.layoutSubtreeIfNeeded()
            gridViewController.view.displayIfNeeded()
            view.displayIfNeeded()
        } else {
            if imageViewController.view.superview == nil {
                let imageView = imageViewController.view
                view.addSubview(imageView, positioned: .below, relativeTo: gridViewController.view)
                imageViewConstraints = makeImageViewConstraints()
                NSLayoutConstraint.activate(imageViewConstraints)
            }
            imageViewController.refreshDisplay()
        }
    }

    private func applyHeight(animated: Bool) {
        filmstripHeightConstraint.constant = effectiveHeight()
        let hide = !isFilmstripAvailable || isFilmstripHidden
        filmstripViewController.view.isHidden = hide

        guard animated else {
            updateOverlayInset()
            view.layoutSubtreeIfNeeded()
            if !hide { filmstripViewController.revealCurrentSelection() }
            onLayoutChange?()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.allowsImplicitAnimation = true
            updateOverlayInset()
            view.layoutSubtreeIfNeeded()
        } completionHandler: { [weak self] in
            if !hide { self?.filmstripViewController.revealCurrentSelection() }
        }
        onLayoutChange?()
    }

    /// 目录没有直接图片时隐藏胶片条，有图片时按上次状态恢复。
    func setFilmstripAvailable(_ available: Bool) {
        guard isFilmstripAvailable != available else { return }
        isFilmstripAvailable = available
        applyHeight(animated: false)
    }

    func toggleFilmstrip() {
        guard isFilmstripAvailable, !isFilmstripHidden else { return }
        isFilmstripCollapsed.toggle()
        filmstripViewController.setCollapsed(isFilmstripCollapsed)
        applyHeight(animated: true)
    }

    func setFilmstripHidden(_ hidden: Bool, persist: Bool = true) {
        guard isFilmstripHidden != hidden else { return }
        isFilmstripHidden = hidden
        if persist {
            UserDefaults.standard.set(hidden, forKey: Self.hiddenKey)
        }
        applyHeight(animated: true)
    }
}
