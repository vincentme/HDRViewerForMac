import AppKit
import QuartzCore

/// 右侧容器：预览铺满，胶片条以悬浮胶囊叠在底部。
///
/// 单张模式下缩略图与画面由渲染器 inset 让开，胶片条保持悬浮观感；
/// 网格模式下胶片条改为占位的底栏，缩略图不会从玻璃后面经过。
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
    /// 网格底边：单张模式下与容器底边重合；网格模式下上抬到胶片条上方，
    /// 让缩略图不再从悬浮玻璃后面经过。
    private var gridBottomConstraint: NSLayoutConstraint!
    private var imageViewConstraints: [NSLayoutConstraint] = []
    private var imageTopConstraint: NSLayoutConstraint!
    private var topInsetLink: CADisplayLink?
    private var bottomInsetLink: CADisplayLink?
    private struct InsetAnimation {
        let start: CGFloat
        let target: CGFloat
        let startedAt: CFTimeInterval
        let duration: TimeInterval
        let completion: (() -> Void)?
    }
    private var topInsetAnimation: InsetAnimation?
    private var bottomInsetAnimation: InsetAnimation?
    private var isAnimatingTopInset = false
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

    deinit {
        topInsetLink?.invalidate()
        bottomInsetLink?.invalidate()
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

        gridBottomConstraint = gridView.bottomAnchor.constraint(equalTo: view.bottomAnchor)

        NSLayoutConstraint.activate(imageViewConstraints + [
            gridView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            gridView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            gridView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            gridBottomConstraint,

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
        imageTopConstraint = imageView.topAnchor.constraint(
            equalTo: view.topAnchor,
            constant: isImageFullBleed ? 0 : view.safeAreaInsets.top
        )
        return [
            imageTopConstraint,
            imageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ]
    }

    /// 沉浸模式：预览顶边贴窗口顶部，画面铺到透明标题栏下面。
    /// 视图高度可以瞬变，但渲染器的 top inset 会同步补偿，让可见 fit 区域连续。
    func setImageFullBleed(_ fullBleed: Bool, animated: Bool = true) {
        guard isImageFullBleed != fullBleed else {
            if !fullBleed { syncImageTopInset() }
            return
        }
        isImageFullBleed = fullBleed
        guard imageViewController.view.superview != nil else { return }
        topInsetLink?.invalidate()
        topInsetLink = nil
        topInsetAnimation = nil
        isAnimatingTopInset = false

        if fullBleed {
            // 先把视图顶到窗口顶部，同时用旧的安全区高度作为渲染器 top inset，
            // 再把它动画到 0；上半部分可见区域不会跳。
            let start = imageTopConstraint.constant
            imageTopConstraint.constant = 0
            imageViewController.setTopOverlayInset(start)
            guard animated else {
                imageViewController.setTopOverlayInset(0)
                return
            }
            animateTopInset(from: start, to: 0, duration: 0.2)
        } else {
            let target = view.safeAreaInsets.top
            guard animated else {
                imageTopConstraint.constant = target
                imageViewController.setTopOverlayInset(0)
                return
            }
            isAnimatingTopInset = true
            animateTopInset(from: imageViewController.currentTopOverlayInset, to: target, duration: 0.2) {
                [weak self] in
                guard let self else { return }
                self.isAnimatingTopInset = false
                self.imageTopConstraint.constant = target
                self.imageViewController.setTopOverlayInset(0)
                self.view.layoutSubtreeIfNeeded()
            }
        }
    }

    private func syncImageTopInset() {
        guard imageTopConstraint != nil,
              !isAnimatingTopInset,
              !isImageFullBleed
        else { return }
        let target = view.safeAreaInsets.top
        guard abs(imageTopConstraint.constant - target) > 0.5 else { return }
        imageTopConstraint.constant = target
    }

    private func animateTopInset(
        from start: CGFloat,
        to target: CGFloat,
        duration: TimeInterval,
        completion: (() -> Void)? = nil
    ) {
        imageViewController.setTopOverlayInset(start)
        guard abs(start - target) > 0.5 else {
            imageViewController.setTopOverlayInset(target)
            completion?()
            return
        }
        topInsetAnimation = InsetAnimation(
            start: start,
            target: target,
            startedAt: CACurrentMediaTime(),
            duration: duration,
            completion: completion
        )
        let link = view.displayLink(target: self, selector: #selector(stepTopInset(_:)))
        link.add(to: .main, forMode: .common)
        topInsetLink = link
    }

    @objc private func stepTopInset(_ link: CADisplayLink) {
        guard let animation = topInsetAnimation else {
            link.invalidate()
            topInsetLink = nil
            return
        }
        let t = min(1, (CACurrentMediaTime() - animation.startedAt) / animation.duration)
        let eased = t * t * (3 - 2 * t)
        imageViewController.setTopOverlayInset(
            animation.start + (animation.target - animation.start) * CGFloat(eased)
        )
        if t >= 1 {
            link.invalidate()
            topInsetLink = nil
            topInsetAnimation = nil
            imageViewController.setTopOverlayInset(animation.target)
            animation.completion?()
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        syncImageTopInset()
    }

    /// 播放条 / HUD 需要让出的底部空间。
    private var overlayInset: CGFloat {
        guard isFilmstripAvailable, !isFilmstripHidden else { return 0 }
        return effectiveHeight() + Self.bottomInset + Self.overlayGap
    }

    /// 网格模式把胶片条当普通底栏：缩略图不再从玻璃后面滑过。
    /// 单张模式仍保留悬浮观感，由渲染器的 bottom inset 让开画面。
    private var shouldDockGrid: Bool {
        viewMode == .grid && isFilmstripAvailable && !isFilmstripHidden
    }

    private func updateOverlayInset(animated: Bool = false, duration: TimeInterval = 0.2) {
        let target = overlayInset
        let docked = shouldDockGrid
        gridBottomConstraint.constant = docked ? -target : 0
        // 网格已经整体抬到胶片条上方，滚动内容不再需要额外的底部空档。
        gridViewController.setBottomOverlayInset(docked ? 0 : target)
        bottomInsetLink?.invalidate()
        bottomInsetLink = nil
        bottomInsetAnimation = nil
        guard animated else {
            imageViewController.setBottomOverlayInset(target)
            return
        }
        animateBottomInset(from: imageViewController.currentBottomOverlayInset, to: target, duration: duration)
    }

    private func animateBottomInset(from start: CGFloat, to target: CGFloat, duration: TimeInterval) {
        imageViewController.setBottomOverlayInset(start)
        guard abs(start - target) > 0.5 else { return }
        bottomInsetAnimation = InsetAnimation(
            start: start,
            target: target,
            startedAt: CACurrentMediaTime(),
            duration: duration,
            completion: nil
        )
        let link = view.displayLink(target: self, selector: #selector(stepBottomInset(_:)))
        link.add(to: .main, forMode: .common)
        bottomInsetLink = link
    }

    @objc private func stepBottomInset(_ link: CADisplayLink) {
        guard let animation = bottomInsetAnimation else {
            link.invalidate()
            bottomInsetLink = nil
            return
        }
        let t = min(1, (CACurrentMediaTime() - animation.startedAt) / animation.duration)
        let eased = t * t * (3 - 2 * t)
        imageViewController.setBottomOverlayInset(
            animation.start + (animation.target - animation.start) * CGFloat(eased)
        )
        if t >= 1 {
            link.invalidate()
            bottomInsetLink = nil
            bottomInsetAnimation = nil
            imageViewController.setBottomOverlayInset(animation.target)
        }
    }

    /// 切换中间画布的浏览模式：网格时隐藏 Metal 预览；网格模式下胶片条
    /// 作为底栏占位（缩略图不会被遮挡），单张模式仍保持悬浮。
    func setViewMode(_ mode: ViewPreferences.ViewMode) {
        guard viewMode != mode else { return }
        viewMode = mode
        let showsGrid = mode == .grid
        gridViewController.view.isHidden = !showsGrid
        if showsGrid {
            // 网格模式下把 Metal 预览整个移出视图树：仅 isHidden 时
            // CAMetalLayer 仍可能留在窗口合成层里，深色外观下会盖住网格。
            topInsetLink?.invalidate()
            topInsetLink = nil
            topInsetAnimation = nil
            isAnimatingTopInset = false
            bottomInsetLink?.invalidate()
            bottomInsetLink = nil
            bottomInsetAnimation = nil
            imageViewController.setTopOverlayInset(0)
            NSLayoutConstraint.deactivate(imageViewConstraints)
            imageViewController.view.removeFromSuperview()
            updateOverlayInset(animated: false)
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
            // 隐藏期间被取消的 inset 动画回到稳定态。
            imageViewController.setTopOverlayInset(0)
            updateOverlayInset(animated: false)
            imageViewController.refreshDisplay()
        }
    }

    private func applyHeight(animated: Bool) {
        filmstripHeightConstraint.constant = effectiveHeight()
        let hide = !isFilmstripAvailable || isFilmstripHidden
        filmstripViewController.view.isHidden = hide

        guard animated else {
            updateOverlayInset(animated: false)
            view.layoutSubtreeIfNeeded()
            if !hide { filmstripViewController.revealCurrentSelection() }
            onLayoutChange?()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.allowsImplicitAnimation = true
            updateOverlayInset(animated: true)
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
