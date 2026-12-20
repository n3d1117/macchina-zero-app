import MZCore
import UIKit
import ZeroKitIOS

final class HomeViewController: CanvasViewController {
    private lazy var screen = HomeScreen(path: path, atlas: canvas.renderContext.atlas, scale: traitCollection.displayScale, zoom: Zoom(traitCollection), scrollView: scrollView)
    private let client = MZClient()
    private let path: String
    private var loading: Task<Void, Never>?
    private var refitting: Task<Void, Never>?
    private var hasAppeared = false

    init(path: String = "/") {
        self.path = path
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        canvas.controller = screen
        title = path == "/" ? "Top" : path == "/new" ? "New" : path.split(separator: "/").last.map(String.init)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: HomeViewController, _) in self.refit() }
        screen.loadNext = { [weak self] path in self?.load(path) }
        screen.open = { [weak self] story in self?.navigationController?.pushViewController(ThreadViewController(story: story), animated: true) }
    }

    override func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        super.scrollViewWillBeginDragging(scrollView)
        screen.retry()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        canvas.requestRender()
        guard let transitionCoordinator, transitionCoordinator.isInteractive else { return screen.deselect() }
        screen.transition = { [weak transitionCoordinator] in transitionCoordinator?.percentComplete ?? 1 }
        transitionCoordinator.notifyWhenInteractionChanges { [weak self] context in
            if context.isCancelled { self?.screen.reselect() } else { self?.screen.deselect() }
        }
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        guard !hasAppeared else { return }
        hasAppeared = true
        load(path)
    }

    private func refit() {
        screen.zoom = Zoom(traitCollection)
        guard refitting == nil, !screen.stale(screen.zoom).isEmpty else { return }
        let width = view.bounds.width, scale = traitCollection.displayScale
        refitting = Task {
            while true {
                let zoom = screen.zoom, stale = screen.stale(zoom)
                if stale.isEmpty { break }
                screen.replace(await HomeScreen.layout(stale, width: width, scale: scale, zoom: zoom))
            }
            refitting = nil
            canvas.requestRender()
        }
    }

    private func load(_ path: String) {
        guard loading == nil else { return }
        let width = view.bounds.width, scale = traitCollection.displayScale
        loading = Task {
            do {
                let page = try await client.feed(path) { [weak self] html in
                    if path == "/" { Task { @MainActor in (self?.navigationController as? Navigation)?.masthead.refresh(html) } }
                }
                let stories = page.items.compactMap { if case .story(let story) = $0 { story } else { nil } }
                screen.append(await HomeScreen.layout(stories, width: width, scale: scale, zoom: screen.zoom), next: page.next)
                refit()
            } catch {
                screen.fail()
            }
            loading = nil
            canvas.requestRender()
        }
    }
}
