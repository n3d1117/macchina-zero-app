import MZCore
import UIKit
import ZeroKitIOS

final class HomeViewController: CanvasViewController {
    private lazy var screen = HomeScreen(path: path, atlas: canvas.renderContext.atlas, scale: traitCollection.displayScale, zoom: Zoom(traitCollection), scrollView: scrollView)
    private let client = MZClient()
    private var path: String
    private var loading: Task<Void, Never>?
    private var refitting: Task<Void, Never>?
    private var hasAppeared = false

    init(path: String = "/") {
        self.path = path
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var address: String? { path }

    private var name: String {
        switch path {
        case "/": "Top"
        case "/new": "New"
        case "/comments": "Comments"
        default: path.split(separator: "?").first.map { $0.hasPrefix("/s/") ? "/" + $0.dropFirst(3) : String($0.dropFirst(3)) } ?? path
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        canvas.controller = screen
        title = name
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: HomeViewController, _) in self.refit() }
        screen.loadNext = { [weak self] path in self?.load(path) }
        screen.logIn = { [weak self] in self?.logIn() }
        screen.showAccount = { [weak self] in self?.showAccount() }
        screen.open = { [weak self] item in
            switch item {
            case .story(let story): self?.navigationController?.pushViewController(ThreadViewController(story: story), animated: true)
            case .comment(let comment): if let story = comment.source?.storyID { self?.open(Site.comment(comment.id, story: story)) }
            }
        }
        screen.go = { [weak self] url in self?.open(url) }
        screen.tab = { [weak self] path in self?.select(path) }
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

    private func select(_ target: String) {
        guard target != path, path.hasPrefix("/u/"), target.split(separator: "?").first == path.split(separator: "?").first,
              let profile = screen.profileModel else { return switchTab(target) }
        cancelOpening()
        loading?.cancel()
        loading = nil
        path = target
        let width = view.bounds.width, scale = traitCollection.displayScale, zoom = screen.zoom
        loading = Task {
            let header = await HomeScreen.layout([], profile: profile, path: target, width: width, scale: scale, zoom: zoom).profile
            guard !Task.isCancelled, let header else { return }
            screen.show(target, profile: header)
            loading = nil
            canvas.requestRender()
            load(target)
        }
    }

    private func refit() {
        screen.zoom = Zoom(traitCollection)
        let first = screen.stale(screen.zoom)
        guard refitting == nil, !first.items.isEmpty || first.profile != nil else { return }
        let width = view.bounds.width, scale = traitCollection.displayScale
        refitting = Task {
            while true {
                let zoom = screen.zoom, stale = screen.stale(zoom), path = path
                if stale.items.isEmpty, stale.profile == nil { break }
                let fresh = await HomeScreen.layout(stale.items, profile: stale.profile, path: path, width: width, scale: scale, zoom: zoom)
                guard path == self.path else { continue }
                screen.replace(fresh.rows, profile: fresh.profile)
            }
            refitting = nil
            canvas.requestRender()
        }
    }

    private func load(_ next: String) {
        guard loading == nil else { return }
        let width = view.bounds.width, scale = traitCollection.displayScale, epoch = Session.shared.epoch, path = path
        loading = Task {
            do {
                let viewer: @Sendable (Data) -> Void = { html in
                    if let viewer = try? MZParser.viewer(html) { Task { @MainActor in Session.shared.receive(viewer, from: epoch) } }
                }
                let page: FeedPage, profile: Profile?
                if path.hasPrefix("/u/") {
                    let data = try await client.load(next)
                    (page, profile) = try await Self.profile(data, viewer: viewer)
                } else {
                    page = try await client.feed(next) { [weak self] html in
                        viewer(html)
                        if next == "/" { Task { @MainActor in (self?.navigationController as? Navigation)?.masthead.refresh(html) } }
                    }
                    profile = nil
                }
                let fresh = await HomeScreen.layout(page.items, profile: profile, path: path, width: width, scale: scale, zoom: screen.zoom)
                guard !Task.isCancelled else { return }
                screen.append(fresh.rows, profile: fresh.profile, next: page.next)
                refit()
            } catch {
                guard !Task.isCancelled else { return }
                screen.fail()
            }
            loading = nil
            canvas.requestRender()
        }
    }

    @concurrent private static func profile(_ data: Data, viewer: @Sendable (Data) -> Void) async throws -> (FeedPage, Profile?) {
        viewer(data)
        let page = try MZParser.profile(data)
        return (page.feed, page.profile)
    }
}
