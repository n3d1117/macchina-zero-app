import MZCore
import UIKit
import ZeroKitIOS

final class HomeViewController: CanvasViewController {
    private lazy var screen = HomeScreen(path: path, search: search, atlas: canvas.renderContext.atlas, scale: traitCollection.displayScale, zoom: Zoom(traitCollection), scrollView: scrollView)
    private let client = MZClient()
    private(set) var path: String
    let search: Search?
    private var loading: Task<Void, Never>?
    private var refitting: Task<Void, Never>?
    private var hasAppeared = false
    private var isRefreshing = false

    init(path: String = "/") {
        self.path = path
        search = nil
        super.init(nibName: nil, bundle: nil)
    }

    init(search: Search) {
        path = search.query.map(MZClient.search) ?? "/search"
        self.search = search
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var address: String? { path }

    private var name: String {
        switch path {
        case "/": "Top"
        case "/new": "New"
        case "/comments": "Comments"
        case "/following": "Following"
        case "/saved": "Saved"
        case "/activity": "Your posts"
        case _ where path.hasPrefix("/replies"): "Replies"
        case _ where search != nil: search?.query.map { "Search: " + $0 } ?? "Search"
        default: path.split(separator: "?").first.map { $0.hasPrefix("/s/") ? "/" + $0.dropFirst(3) : String($0.dropFirst(3)) } ?? path
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        page = screen
        title = name
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: HomeViewController, _) in self.refit() }
        if let search { host(search) }
        screen.loadNext = { [weak self] path in self?.load(path) }
        screen.logIn = { [weak self] in self?.logIn() }
        screen.showAccount = { [weak self] in self?.showAccount() }
        screen.logOut = { [weak self] in
            guard let view = self?.view else { return }
            Dialog.show(in: view.window ?? view, title: "Log out?", paragraphs: [[Markdown.Span(text: "You’ll need your access key to log in again.")]],
                        actions: [Dialog.Action(title: "Cancel"), Dialog.Action(title: "Log out") {
                            self?.navigationController?.popToRootViewController(animated: true)
                            Session.shared.logOut()
                        }])
        }
        screen.open = { [weak self] item in
            switch item {
            case .story(var story):
                if story.community == nil, let path = self?.path, path.hasPrefix("/s/") { story.community = path.split(separator: "?").first?.dropFirst(3).removingPercentEncoding }
                self?.navigationController?.pushViewController(ThreadViewController(story: story), animated: true)
            case .comment(let comment): if let story = comment.storyID { self?.open(Site.comment(comment.id, story: story)) }
            case .subscription: break
            }
        }
        screen.go = { [weak self] url in self?.open(url) }
        screen.vote = { [weak self] id, request, done in
            self?.vote(id, request) {
                done()
                self?.canvas.requestRender()
            }
        }
        screen.share = { [weak self] in self?.share($0, from: $1) }
        screen.host = { [weak self] in self?.host($0) }
        screen.edit = { [weak self] in self?.edit($0) }
        screen.delete = { [weak self] in self?.delete($0) }
        screen.post = { [weak self] composer, anonymous in
            self?.post(composer, anonymous: anonymous) { id in
                self?.screen.closeReply()
                self?.announce(story: composer.root)
                self?.open(Site.comment(id, story: composer.root))
                Task { _ = await self?.refresh() }
            }
        }
        screen.unsubscribe = { [weak self] in self?.unsubscribe($0) }
        screen.tab = { [weak self] path in self?.leave(for: path) }
        screen.subscribe = { [weak self] in
            guard let self, path.hasPrefix("/s/"), let name = path.split(separator: "?").first?.dropFirst(3).removingPercentEncoding else { return }
            toggleSubscription(name) { busy in
                self.screen.subscribing = busy
                self.canvas.requestRender()
            }
        }
    }

    override func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        super.scrollViewWillBeginDragging(scrollView)
        if !screen.isEmpty { screen.retry() }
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
        screen.title(width: view.bounds.width)
        if search == nil || search?.query != nil { load(path) }
        if let search, search.query == nil { Keyboard.show(for: search.field) }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        search?.field.resignFirstResponder()
    }

    // MARK: Search

    private func host(_ search: Search) {
        scrollView.addSubview(search.field)
        scrollView.keyboardDismissMode = .onDrag
        canvas.accessibleViews = [search.field]
        search.submit = { [weak self] in self?.find($0) }
        search.changed = { [weak self] in self?.canvas.requestRender() }
        search.moved = { [weak self] in (self?.navigationController as? Navigation)?.masthead.update() }
        search.cancel = { [weak self] in self?.toggleSearch() }
    }

    private func find(_ query: String) {
        path = MZClient.search(query)
        title = name
        screen.show(path)
        search?.isBusy = true
        search?.answer = nil
        scrollView.setContentOffset(.zero, animated: false)
        canvas.requestRender()
        loading?.cancel()
        let asked = path
        loading = Task {
            do {
                let fresh = try await fetch(asked)
                guard !Task.isCancelled else { return }
                screen.reload(fresh.rows, profile: nil, band: nil, next: fresh.next)
                refit()
                UIAccessibility.post(notification: .announcement, argument: search?.answer ?? "\(fresh.rows.count)\(fresh.next == nil ? "" : "+") stories")
            } catch {
                guard !Task.isCancelled else { return }
                screen.fail(clearing: true)
                askRules(error)
            }
            search?.isBusy = false
            loading = nil
            canvas.requestRender()
        }
    }

    override func toggleSearch() {
        guard let search else { return super.toggleSearch() }
        guard let navigationController, navigationController.topViewController === self, navigationController.transitionCoordinator == nil else { return }
        Dropdown.open = nil
        guard let base = search.base else {
            navigationController.popViewController(animated: true)
            return
        }
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        search.close { [weak self, weak base] in
            guard let self, navigationController.topViewController === self, navigationController.transitionCoordinator == nil else { return }
            loading?.cancel()
            navigationController.popViewController(animated: false)
            base?.swapIn()
        }
    }

    /// A tab picked while searching belongs to the page below: search closes over it, or its sibling takes its place.
    private func leave(for path: String) {
        guard let base = search?.base, let navigationController, navigationController.topViewController === self else { return switchTab(path) }
        if base.address == path { return toggleSearch() }
        guard let tabs = base.tabs, let i = tabs.paths.firstIndex(of: path), let page = tabs.page(i, from: base) else { return switchTab(path) }
        base.align(page)
        navigationController.setViewControllers(navigationController.viewControllers.dropLast(2) + [page], animated: false)
        page.swapIn()
    }

    override func accessibilityPerformEscape() -> Bool {
        guard search != nil else { return super.accessibilityPerformEscape() }
        toggleSearch()
        return true
    }

    override func begin(from page: CanvasViewController) {
        guard !hasAppeared else { return }
        hasAppeared = true
        if let header = (page as? HomeViewController)?.screen.profileHeader, header.profile != nil, header.zoom == screen.zoom { screen.show(path, profile: header) }
        screen.title(width: view.bounds.width)
        load(path)
    }

    private func refit() {
        if screen.zoom != Zoom(traitCollection) {
            screen.zoom = Zoom(traitCollection)
            screen.title(width: view.bounds.width)
        }
        if search != nil { canvas.requestRender() }
        if let banner = screen.banner, banner.zoom != screen.zoom {
            let zoom = screen.zoom
            Task {
                screen.banner = await HomeScreen.banner(banner.info, width: banner.width, zoom: zoom)
                canvas.requestRender()
            }
        }
        let first = screen.stale(screen.zoom)
        guard refitting == nil, !first.items.isEmpty || first.profile != nil || !first.stories.isEmpty else { return }
        let width = view.bounds.width, scale = traitCollection.displayScale
        refitting = Task {
            while true {
                let zoom = screen.zoom, stale = screen.stale(zoom), path = path, generation = screen.generation
                if stale.items.isEmpty, stale.profile == nil, stale.stories.isEmpty { break }
                let fresh = await HomeScreen.layout(stale.items, profile: stale.profile, stories: stale.stories, path: path, width: width, scale: scale, zoom: zoom)
                guard path == self.path, generation == screen.generation else { continue }
                screen.replace(fresh.rows, profile: fresh.profile, band: fresh.band)
            }
            refitting = nil
            canvas.requestRender()
        }
    }

    override func viewerChanged() {
        guard hasAppeared else { return }
        Task { _ = await refresh() }
    }

    override func apply(_ id: Int, _ result: VoteResult) {
        update(screen.revised(id, result))
    }

    override var unreadInView: [Int] {
        path.hasPrefix("/replies") ? screen.unread() : screen.unread(from: scrollView.contentOffset.y + view.safeAreaInsets.top, to: scrollView.contentOffset.y + view.bounds.height)
    }

    override func read(_ ids: Set<Int>) { update(screen.read(ids)) }

    override var community: String { path.hasPrefix("/s/") ? String(path.dropFirst(3).split(separator: "?")[0]) : "" }

    override var typing: (field: TextArea, bottom: CGFloat)? { screen.typing }

    override func postsChanged(_ story: Int, isStory: Bool) {
        guard hasAppeared, search == nil, isStory || ["/comments", "/activity", "/saved"].contains(path) || path.hasPrefix("/replies") || path.hasPrefix("/u/") || path.hasSuffix("?show=comments") else { return }
        Task { _ = await refresh() }
    }

    private func unsubscribe(_ id: Int) {
        guard case .member(let account) = Session.shared.state else { return logIn() }
        Haptics.tap(view)
        Task {
            do {
                try await client.subscribe(story: id, false, csrf: account.csrf)
                _ = await refresh()
            } catch { fail(error) }
        }
    }

    private func update(_ items: [FeedRow.Entry]) {
        guard !items.isEmpty else { return }
        let width = view.bounds.width, scale = traitCollection.displayScale, zoom = screen.zoom, path = path, generation = screen.generation
        Task {
            let fresh = await HomeScreen.layout(items, profile: nil, path: path, width: width, scale: scale, zoom: zoom)
            guard generation == screen.generation else { return }
            screen.replace(fresh.rows, profile: nil)
            canvas.requestRender()
        }
    }

    private typealias Fresh = (rows: [FeedRow], profile: ProfileHeader?, next: String?, banner: Banner?, band: HomeCommunities?)

    private func fetch(_ next: String) async throws -> Fresh {
        let width = view.bounds.width, scale = traitCollection.displayScale, epoch = Session.shared.epoch, path = path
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
            if let search, next == self.path { search.answer = page.message }
        }
        let fresh = await HomeScreen.layout(FeedRow.entries(page.items), profile: profile, stories: next == "/" ? page.communityStories : [], path: path, width: width, scale: scale, zoom: screen.zoom)
        return (fresh.rows, fresh.profile, page.next, await HomeScreen.banner(page.info, width: width, zoom: screen.zoom), fresh.band)
    }

    override func refresh() async -> Bool {
        if search != nil, search?.query == nil { return true }
        loading?.cancel()
        loading = nil
        isRefreshing = true
        defer { isRefreshing = false }
        let asked = path
        let fresh: Fresh
        do { fresh = try await fetch(asked) } catch {
            search?.isBusy = false
            if screen.isEmpty { screen.fail() }
            askRules(error)
            return false
        }
        guard asked == path else { return true }
        search?.isBusy = false
        screen.reload(fresh.rows, profile: fresh.profile, band: fresh.band, next: fresh.next)
        screen.banner = fresh.banner ?? screen.banner
        if let header = fresh.profile, let tabs {
            for i in tabs.paths.indices where i != tabIndex {
                if let other = tabs.loaded(i) as? HomeViewController, other.screen.zoom == header.zoom { other.screen.replace([], profile: header.showing(other.path)) }
            }
        }
        refit()
        canvas.requestRender()
        acknowledge()
        return true
    }

    private func load(_ next: String) {
        guard loading == nil, !isRefreshing else { return }
        loading = Task {
            do {
                let fresh = try await fetch(next)
                guard !Task.isCancelled else { return }
                screen.append(fresh.rows, profile: fresh.profile, band: fresh.band, next: fresh.next)
                screen.banner = fresh.banner ?? screen.banner
                refit()
                acknowledge(after: path.hasPrefix("/replies") ? .milliseconds(100) : .milliseconds(750))
            } catch {
                guard !Task.isCancelled else { return }
                screen.fail()
                askRules(error)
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
