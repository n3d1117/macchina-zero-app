import MZCore
#if os(macOS)
import AppKit
import ZeroKitMac
#else
import UIKit
import ZeroKitIOS
#endif

final class ThreadViewController: CanvasViewController {
    private var story: Story
    private let comment: Int?
    private let newest: Bool
    private var duplicate: Duplicate?
    var storyID: Int { story.id }
    override var community: String { story.community ?? "" }
    private var screen: ThreadScreen?
    override var subtitle: String? { story.author.name }
    private var producer: Task<Void, Never>?
    private var consumer: Task<Void, Never>?
    private var refitting: Task<Void, Never>?

    init(story: Story, comment: Int? = nil, newest: Bool = false, duplicate: Duplicate? = nil) {
        self.story = story
        self.comment = comment
        self.newest = newest
        self.duplicate = duplicate
        super.init(nibName: nil, bundle: nil)
        title = story.title
    }

    required init?(coder: NSCoder) { fatalError() }

    isolated deinit {
        producer?.cancel()
        consumer?.cancel()
        refitting?.cancel()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        Visited.insert(story.id)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        start()
    }

    override func siblings() -> Tabs? {
        let story = story
        return Tabs(["Thread", "Newest"], self, at: newest ? 1 : 0) { [weak self] in ThreadViewController(story: self?.story ?? story, newest: $0 == 1) }
    }

    override func begin(from page: CanvasViewController) { start(like: (page as? ThreadViewController)?.screen) }

    private func start(like other: ThreadScreen? = nil) {
        guard screen == nil else { return }
        let screen = ThreadScreen(story: story, newest: newest, like: other, atlas: canvas.renderContext.atlas, scale: traitCollection.displayScale, zoom: fit, scrollView: scrollView)
        screen.perform = { [weak self] action in
            switch action {
            case .open(let url): self?.open(url)
            }
        }
        screen.retry = { [weak self] in self?.load() }
        screen.logIn = { [weak self] in self?.logIn() }
        screen.showAccount = { [weak self] in self?.showAccount() }
        screen.layoutChanged = { [weak self] in self?.layoutChanged() }
        screen.subscribe = { [weak self, weak screen] in
            guard let name = screen?.communityName else { return }
            self?.toggleSubscription(name) { busy in
                screen?.subscribing = busy
                self?.canvas.requestRender()
            }
        }
        screen.share = { [weak self] in self?.share($0, from: $1) }
        screen.sort = { [weak self] in self?.sort($0, jump: $1) }
        screen.vote = { [weak self] id, request, done in
            self?.vote(id, request) {
                done()
                self?.canvas.requestRender()
            }
        }
        screen.host = { [weak self] in self?.host($0) }
        screen.edit = { [weak self] in self?.edit($0) }
        screen.delete = { [weak self] in self?.delete($0) }
        screen.anonymize = { [weak self] in self?.anonymize($0) }
        screen.report = { [weak self] in self?.report($0, version: $1) }
        screen.follow = { [weak self] in self?.follow($0) }
        screen.retarget = { [weak self] in self?.relayout(Set($0)) }
        screen.post = { [weak self] composer, anonymous in self?.post(composer, anonymous: anonymous) { self?.posted($0) } }
        screen.separate = { [weak self] in
            guard let self else { return }
            present(FormViewController.sheet(.separate($0, community), over: self), animated: true)
        }
        if let duplicate { screen.show(duplicate) }
        if let comment { screen.jump(to: comment) }
        self.screen = screen
        page = screen
        load()
    }

    override var typing: (field: any FormField, bottom: CGFloat)? { screen?.typing }

    override func formChanged() {
        screen?.formChanged()
        super.formChanged()
    }

    override var unreadInView: [Int] { screen?.unread(from: scrollView.contentOffset.y + view.safeAreaInsets.top, to: scrollView.contentOffset.y + view.bounds.height) ?? [] }

    override func read(_ ids: Set<Int>) {
        guard let screen else { return }
        relayout(screen.comments(ids).map {
            var comment = $0
            comment.isUnread = false
            return comment
        })
    }

    /// The site lands on the new comment in the full thread.
    private func posted(_ id: Int) {
        announce(story: story.id)
        guard !newest else { return sort(false, jump: id) }
        Task {
            screen?.closeReply()
            if await refresh() { screen?.jump(to: id) }
            canvas.requestRender()
        }
    }

    override func postsChanged(_ story: Int, isStory: Bool) {
        guard story == self.story.id, screen != nil else { return }
        Task { _ = await refresh() }
    }

    private func follow(_ follow: Bool) {
        guard let screen, !screen.isFollowing, case .member(let account) = Session.shared.state else { return }
        Haptics.tap(view)
        screen.isFollowing = true
        Task {
            do {
                try await MZClient().subscribe(story: story.id, follow, csrf: account.csrf)
                screen.isSubscribed = follow
                (tabs?.loaded(newest ? 0 : 1) as? ThreadViewController)?.screen?.isSubscribed = follow
                UIAccessibility.post(notification: .announcement, argument: follow ? "Subscribed" : "Unsubscribed")
            } catch { fail(error) }
            screen.isFollowing = false
            canvas.requestRender()
        }
    }

    private func relayout(_ ids: Set<Int>) {
        guard let screen else { return }
        relayout(screen.comments(ids).filter(\.isOwn))
    }

    private func relayout(_ comments: [Comment]) {
        guard let screen, !comments.isEmpty else { return }
        var layout = ThreadLayout(width: screen.zoom.width, scale: traitCollection.displayScale, zoom: screen.zoom, now: Int(Date().timeIntervalSince1970))
        layout.names = screen.names()
        layout.target = screen.current
        Task {
            let (_, _, rows) = await Self.refit(ThreadScreen.Stale(body: nil, comments: comments, names: layout.names), layout)
            screen.replace(body: nil, comments: rows)
            refit()
            canvas.requestRender()
        }
    }

    override func showInPlace(_ id: Int, comment: Int?, newest: Bool) -> Bool {
        guard id == story.id, screen != nil else { return false }
        sort(newest, jump: comment)
        return true
    }

    /// Like the site, links from Newest open the comment in the full thread.
    private func sort(_ newest: Bool, jump id: Int?) {
        guard newest != self.newest, let other = tabs?.page(newest ? 1 : 0, from: self) as? ThreadViewController else {
            screen?.jump(to: id)
            return canvas.requestRender()
        }
        if let id, let screen = other.screen {
            if screen.lacks(id) { screen.reload() }
            screen.jump(to: id)
        }
        slide(to: newest ? 1 : 0)
    }

    override func resized() {
        screen?.resize(fit)
        refit()
    }

    private func refit() {
        if let screen, let banner = screen.banner, banner.zoom != screen.zoom {
            let zoom = screen.zoom
            Task {
                let banner = await Self.banner(banner.info, width: zoom.width, zoom: zoom)
                guard screen.zoom == zoom else { return }
                screen.banner = banner
                canvas.requestRender()
            }
        }
        guard refitting == nil, screen?.stale() != nil else { return }
        let scale = traitCollection.displayScale, now = Int(Date().timeIntervalSince1970)
        refitting = Task { [weak self] in
            while let screen = self?.screen, let stale = screen.stale() {
                var layout = ThreadLayout(width: screen.zoom.width, scale: scale, zoom: screen.zoom, now: now)
                layout.names = stale.names
                layout.target = screen.current
                let (lead, body, comments) = await Self.refit(stale, layout)
                if Task.isCancelled { return }
                if let lead, screen.stale()?.lead == lead.story { screen.replace(lead: lead) }
                screen.replace(body: body, comments: comments)
            }
            self?.refitting = nil
            self?.canvas.requestRender()
        }
    }

    override func viewerChanged() {
        duplicate = nil
        screen?.dropDuplicate()
        Task { _ = await refresh() }
    }

    override func apply(_ id: Int, _ result: VoteResult) {
        guard let screen else { return }
        let revised = screen.revised(id, result)
        let zoom = screen.zoom, width = zoom.width, scale = traitCollection.displayScale, now = Int(Date().timeIntervalSince1970)
        if let story = revised.story {
            self.story = story
            Task {
                let row = await Self.lead(story, width: width, scale: scale, zoom: zoom, now: now)
                screen.replace(lead: row)
                refit()
                canvas.requestRender()
            }
        }
        if let comment = revised.comment {
            var layout = ThreadLayout(width: width, scale: scale, zoom: zoom, now: now)
            layout.names = revised.names
            layout.target = screen.current
            Task {
                let (_, _, rows) = await Self.refit(ThreadScreen.Stale(body: nil, comments: [comment], names: revised.names), layout)
                screen.replace(body: nil, comments: rows)
                refit()
                canvas.requestRender()
            }
        }
    }

    @concurrent private static func lead(_ story: Story, width: CGFloat, scale: CGFloat, zoom: Zoom, now: Int) async -> StoryRow {
        StoryRow(story, width: width, scale: scale, zoom: zoom, now: now, lead: true)
    }

    @concurrent private static func banner(_ info: CommunityInfo, width: CGFloat, zoom: Zoom) async -> Banner { Banner(info, width: width, zoom: zoom) }

    @concurrent private static func refit(_ stale: ThreadScreen.Stale, _ layout: ThreadLayout) async -> (StoryRow?, LeadBody?, [CommentLayout]) {
        var layout = layout
        let lead = stale.lead.map { StoryRow($0, width: layout.width, scale: layout.scale, zoom: layout.zoom, now: layout.now, lead: true) }
        return (lead, stale.body.map(layout.body), layout.comments(stale.comments))
    }

    private func load() {
        producer?.cancel()
        consumer?.cancel()
        refitting?.cancel()
        refitting = nil
        let (stream, continuation) = AsyncStream.makeStream(of: ThreadBatch.self)
        let id = story.id, newest = newest, zoom = fit, width = zoom.width, scale = traitCollection.displayScale, now = Int(Date().timeIntervalSince1970), epoch = Session.shared.epoch, target = screen?.current
        producer = Task.detached { await Self.produce(target: target, id: id, newest: newest, width: width, scale: scale, zoom: zoom, now: now, epoch: epoch, into: continuation) }
        consumer = Task { [weak self] in
            defer { self?.acknowledge() }
            for await batch in stream {
                guard let self, let screen, !Task.isCancelled else { return }
                receive(batch, screen)
                if case .failed(let rules?) = batch { askRules(ParseError.rules(rules)) }
                if !screen.fits(batch) { refit() }
                canvas.requestRender()
            }
        }
        refit()
    }

    private func receive(_ batch: ThreadBatch, _ screen: ThreadScreen) {
        screen.receive(batch)
        // The history menu names the author too.
        if case .lead(let row) = batch { (story, title) = (row.story, row.story.title) }
    }

    /// Fetches the whole thread first, so the old one stays up until the new one is in hand.
    override func refresh() async -> Bool {
        let (stream, continuation) = AsyncStream.makeStream(of: ThreadBatch.self)
        let id = story.id, newest = newest, zoom = fit, width = zoom.width, scale = traitCollection.displayScale, now = Int(Date().timeIntervalSince1970), epoch = Session.shared.epoch, target = screen?.current
        Task.detached { await Self.produce(target: target, id: id, newest: newest, width: width, scale: scale, zoom: zoom, now: now, epoch: epoch, into: continuation) }
        var batches: [ThreadBatch] = []
        for await batch in stream { batches.append(batch) }
        if case .failed(let rules?) = batches.last { askRules(ParseError.rules(rules)) }
        guard case .done = batches.last, let screen else { return false }
        producer?.cancel()
        consumer?.cancel()
        refitting?.cancel()
        refitting = nil
        screen.reset()
        for batch in batches { receive(batch, screen) }
        if !batches.allSatisfy(screen.fits) { refit() }
        acknowledge()
        canvas.requestRender()
        return true
    }

    private nonisolated static func rules(_ error: any Error) -> RulesUpdate? {
        if case ParseError.rules(let rules) = error { rules } else { nil }
    }

    private nonisolated static func produce(target: Int?, id: Int, newest: Bool, width: CGFloat, scale: CGFloat, zoom: Zoom, now: Int, epoch: Int, into continuation: AsyncStream<ThreadBatch>.Continuation) async {
        var layout = ThreadLayout(width: width, scale: scale, zoom: zoom, now: now)
        layout.target = target
        do {
            try await MZClient().thread(id, newest: newest, isolation: nil) { update in
                switch update {
                case .header(let header):
                    if let story = header.story { continuation.yield(.lead(StoryRow(story, width: width, scale: scale, zoom: zoom, now: now, lead: true))) }
                    continuation.yield(.discussion(header))
                    Task { @MainActor in Session.shared.isLimited = header.isLimited }
                    continuation.yield(.body(layout.body(header.markdown), count: header.commentCount))
                    if let info = header.info { continuation.yield(.banner(Banner(info, width: width, zoom: zoom))) }
                case .comments(let comments):
                    continuation.yield(.comments(layout.comments(comments)))
                case .viewer(let viewer):
                    Task { @MainActor in Session.shared.receive(viewer, from: epoch) }
                }
            }
            continuation.yield(.done)
        } catch {
            if !Task.isCancelled { continuation.yield(.failed(Self.rules(error))) }
        }
        continuation.finish()
    }
}
