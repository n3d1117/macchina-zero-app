import MZCore
import UIKit
import ZeroKitIOS

final class ThreadViewController: CanvasViewController {
    private let story: Story
    private var screen: ThreadScreen?
    private var producer: Task<Void, Never>?
    private var consumer: Task<Void, Never>?
    private var opening: Task<Void, Never>?
    private var refitting: Task<Void, Never>?

    init(story: Story) {
        self.story = story
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    isolated deinit {
        producer?.cancel()
        consumer?.cancel()
        opening?.cancel()
        refitting?.cancel()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        Visited.insert(story.id)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        opening?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: ThreadViewController, _) in
            self.screen?.resize(Zoom(self.traitCollection))
            self.refit()
        }
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        guard screen == nil else { return }
        let screen = ThreadScreen(story: story, atlas: canvas.renderContext.atlas, scale: traitCollection.displayScale, zoom: Zoom(traitCollection), width: view.bounds.width, scrollView: scrollView)
        screen.perform = { [weak self] action in
            switch action {
            case .back: self?.navigationController?.popViewController(animated: true)
            case .open(let url): self?.open(url)
            }
        }
        screen.retry = { [weak self] in self?.load() }
        screen.layoutChanged = { [weak self] in self?.layoutChanged() }
        self.screen = screen
        canvas.controller = screen
        load()
    }

    private func open(_ url: URL) {
        opening?.cancel()
        guard let id = Self.item(url) else { return browse(url) }
        opening = Task { [weak self] in
            let story = try? await Self.story(id)
            guard let self, !Task.isCancelled, navigationController?.topViewController === self,
                  navigationController?.transitionCoordinator == nil, presentedViewController == nil else { return }
            if let story {
                navigationController?.pushViewController(ThreadViewController(story: story), animated: true)
            } else {
                browse(url)
            }
        }
    }

    private static func item(_ url: URL) -> Int? {
        guard url.host() == MZClient.site.host(), url.query() == nil, url.fragment() == nil,
              url.pathComponents.count >= 3, url.pathComponents[1] == "item" else { return nil }
        return Int(url.pathComponents[2])
    }

    @concurrent private static func story(_ id: Int) async throws -> Story? {
        struct Found: Error { let story: Story? }
        do {
            try await MZClient().thread(id, isolation: nil) { if case .header(let header) = $0 { throw Found(story: header.story) } }
        } catch let found as Found {
            return found.story
        }
        return nil
    }

    private func refit() {
        guard refitting == nil, screen?.stale() != nil else { return }
        let width = view.bounds.width, scale = traitCollection.displayScale, now = Int(Date().timeIntervalSince1970)
        refitting = Task { [weak self] in
            while let screen = self?.screen, let stale = screen.stale() {
                var layout = ThreadLayout(width: width, scale: scale, zoom: screen.zoom, now: now)
                layout.names = stale.names
                let (body, comments) = await Self.refit(stale, layout)
                if Task.isCancelled { return }
                screen.replace(body: body, comments: comments)
            }
            self?.refitting = nil
            self?.canvas.requestRender()
        }
    }

    @concurrent private static func refit(_ stale: ThreadScreen.Stale, _ layout: ThreadLayout) async -> (LeadBody?, [CommentLayout]) {
        var layout = layout
        return (stale.body.map(layout.body), layout.comments(stale.comments))
    }

    private func load() {
        producer?.cancel()
        consumer?.cancel()
        refitting?.cancel()
        refitting = nil
        let (stream, continuation) = AsyncStream.makeStream(of: ThreadBatch.self)
        let id = story.id, width = view.bounds.width, scale = traitCollection.displayScale, zoom = Zoom(traitCollection), now = Int(Date().timeIntervalSince1970)
        producer = Task.detached { await Self.produce(id: id, width: width, scale: scale, zoom: zoom, now: now, into: continuation) }
        consumer = Task { [weak self] in
            for await batch in stream {
                guard let self, let screen else { return }
                screen.receive(batch)
                if !screen.fits(batch) { refit() }
                canvas.requestRender()
            }
        }
    }

    private nonisolated static func produce(id: Int, width: CGFloat, scale: CGFloat, zoom: Zoom, now: Int, into continuation: AsyncStream<ThreadBatch>.Continuation) async {
        var layout = ThreadLayout(width: width, scale: scale, zoom: zoom, now: now)
        do {
            try await MZClient().thread(id, isolation: nil) { update in
                switch update {
                case .header(let header):
                    continuation.yield(.body(layout.body(header.markdown), count: header.commentCount))
                case .comments(let comments):
                    continuation.yield(.comments(layout.comments(comments)))
                }
            }
            continuation.yield(.done)
        } catch {
            if !Task.isCancelled { continuation.yield(.failed) }
        }
        continuation.finish()
    }
}
