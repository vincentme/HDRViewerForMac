import AppKit

/// 右侧容器：上方预览、下方胶片条。
///
/// 胶片条固定高度，窗口变高时只让预览区变大；收起时只留标题栏，
/// 这样即使折叠也还有展开入口。
final class ContentContainerViewController: NSViewController {
    static let filmstripHeight: CGFloat = 112
    static let collapsedHeight: CGFloat = 28

    private let imageViewController: ImageViewController
    private let filmstripViewController: FilmstripViewController
    private var filmstripHeightConstraint: NSLayoutConstraint?

    /// 当前目录有没有直接图片；没有时整条隐藏，把高度让给预览。
    private(set) var isFilmstripAvailable = true
    private(set) var isFilmstripCollapsed = false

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

        addChild(imageViewController)
        addChild(filmstripViewController)

        let imageView = imageViewController.view
        imageView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(imageView)

        let filmstripView = filmstripViewController.view
        filmstripView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(filmstripView)

        let height = filmstripView.heightAnchor.constraint(equalToConstant: Self.filmstripHeight)
        filmstripHeightConstraint = height

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: view.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: filmstripView.topAnchor),

            filmstripView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            filmstripView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            filmstripView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            height
        ])

        filmstripViewController.onToggleCollapse = { [weak self] in
            self?.toggleFilmstrip()
        }
    }

    /// 目录没有直接图片时隐藏胶片条，有图片时按上次的折叠状态恢复。
    func setFilmstripAvailable(_ available: Bool) {
        guard isFilmstripAvailable != available else { return }
        isFilmstripAvailable = available
        filmstripViewController.view.isHidden = !available
        applyFilmstripHeight(animated: false)
    }

    func toggleFilmstrip() {
        guard isFilmstripAvailable else { return }
        isFilmstripCollapsed.toggle()
        filmstripViewController.setCollapsed(isFilmstripCollapsed)
        applyFilmstripHeight(animated: true)
    }

    private func applyFilmstripHeight(animated: Bool) {
        let height: CGFloat
        if !isFilmstripAvailable {
            height = 0
        } else if isFilmstripCollapsed {
            height = Self.collapsedHeight
        } else {
            height = Self.filmstripHeight
        }
        filmstripHeightConstraint?.constant = height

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
}
