import AppKit

/// 右侧容器：上方预览、下方胶片条，中间是可拖动的分隔线。
///
/// 胶片条高度可拖、可折叠、可隐藏；高度与隐藏状态写入 UserDefaults。
final class ContentContainerViewController: NSViewController {
    static let defaultFilmstripHeight: CGFloat = 112
    static let collapsedHeight: CGFloat = 28
    private static let minFilmstripHeight: CGFloat = 28
    private static let minImageHeight: CGFloat = 200
    private static let heightKey = "HDRViewer.FilmstripHeight"
    private static let hiddenKey = "HDRViewer.FilmstripHidden"

    private let imageViewController: ImageViewController
    private let filmstripViewController: FilmstripViewController

    private var divider: PaneDividerView!
    private var filmstripHeightConstraint: NSLayoutConstraint!

    /// 当前目录有没有直接图片；没有时整条隐藏，把高度让给预览。
    private(set) var isFilmstripAvailable = true
    private(set) var isFilmstripCollapsed = false
    private(set) var isFilmstripHidden = false

    private var storedHeight: CGFloat = defaultFilmstripHeight

    init(imageViewController: ImageViewController, filmstripViewController: FilmstripViewController) {
        self.imageViewController = imageViewController
        self.filmstripViewController = filmstripViewController
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    override func loadView() {
        view = NSView()

        let defaults = UserDefaults.standard
        isFilmstripHidden = defaults.bool(forKey: Self.hiddenKey)
        let saved = defaults.object(forKey: Self.heightKey) as? Double
        storedHeight = CGFloat(saved ?? Double(Self.defaultFilmstripHeight))

        addChild(imageViewController)
        addChild(filmstripViewController)

        let imageView = imageViewController.view
        imageView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(imageView)

        divider = PaneDividerView()
        divider.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(divider)

        let filmstripView = filmstripViewController.view
        filmstripView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(filmstripView)

        filmstripHeightConstraint = filmstripView.heightAnchor.constraint(
            equalToConstant: effectiveHeight()
        )

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: view.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: divider.topAnchor),

            divider.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),
            divider.topAnchor.constraint(equalTo: filmstripView.topAnchor),

            filmstripView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            filmstripView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            filmstripView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            filmstripHeightConstraint
        ])

        divider.onDrag = { [weak self] delta in
            self?.dragFilmstrip(by: delta)
        }

        filmstripView.isHidden = !isFilmstripAvailable || isFilmstripHidden
        divider.isHidden = filmstripView.isHidden

        filmstripViewController.onToggleCollapse = { [weak self] in
            self?.toggleFilmstrip()
        }
    }

    private func effectiveHeight() -> CGFloat {
        if !isFilmstripAvailable || isFilmstripHidden { return 0 }
        if isFilmstripCollapsed { return Self.collapsedHeight }
        return storedHeight
    }

    private func applyHeight(animated: Bool) {
        filmstripHeightConstraint.constant = effectiveHeight()
        let hide = !isFilmstripAvailable || isFilmstripHidden
        filmstripViewController.view.isHidden = hide
        divider.isHidden = hide

        guard animated else {
            view.layoutSubtreeIfNeeded()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.allowsImplicitAnimation = true
            view.layoutSubtreeIfNeeded()
        }
    }

    private func dragFilmstrip(by delta: CGFloat) {
        guard isFilmstripAvailable, !isFilmstripHidden, !isFilmstripCollapsed else { return }
        let maxHeight = view.bounds.height - Self.minImageHeight
        guard maxHeight > Self.minFilmstripHeight else { return }
        let target = min(max(storedHeight + delta, Self.minFilmstripHeight), maxHeight)
        guard abs(target - storedHeight) > 0.5 else { return }
        storedHeight = target
        filmstripHeightConstraint.constant = target
        UserDefaults.standard.set(Double(target), forKey: Self.heightKey)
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

    #if DEBUG
    func debugDragFilmstrip(by delta: CGFloat) { dragFilmstrip(by: delta) }
    #endif

    func setFilmstripHidden(_ hidden: Bool) {
        guard isFilmstripHidden != hidden else { return }
        isFilmstripHidden = hidden
        UserDefaults.standard.set(hidden, forKey: Self.hiddenKey)
        applyHeight(animated: true)
    }
}
