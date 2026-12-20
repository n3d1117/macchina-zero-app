import MZCore
import SafariServices
import UIKit
import ZeroKitIOS

final class ThreadViewController: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private let story: Story
    private let canvas = try! ZeroKitIOSCanvasView { name, size, _, scale in
        MainActor.assumeIsolated { Sprites.rasterize(name, size, scale) }
    }
    private let scrollView = UIScrollView()
    private var screen: ThreadScreen?
    private var producer: Task<Void, Never>?
    private var consumer: Task<Void, Never>?
    private var opening: Task<Void, Never>?
    private var touchedWhileGliding = false

    init(story: Story) {
        self.story = story
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        producer?.cancel()
        consumer?.cancel()
        opening?.cancel()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        opening?.cancel()
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func loadView() { view = canvas }

    override func viewDidLoad() {
        super.viewDidLoad()
        scrollView.delegate = self
        scrollView.alwaysBounceVertical = true
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.automaticallyAdjustsScrollIndicatorInsets = false
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.delegate = self
        scrollView.addGestureRecognizer(tap)
        view.addSubview(scrollView)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scrollView.frame = view.bounds
        scrollView.verticalScrollIndicatorInsets = view.safeAreaInsets
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        guard screen == nil else { return }
        let screen = ThreadScreen(story: story, atlas: canvas.renderContext.atlas, scale: traitCollection.displayScale, width: view.bounds.width, scrollView: scrollView)
        screen.perform = { [weak self] action in
            switch action {
            case .back: self?.navigationController?.popViewController(animated: true)
            case .open(let url): self?.open(url)
            }
        }
        screen.retry = { [weak self] in self?.load() }
        self.screen = screen
        canvas.controller = screen
        load()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { canvas.requestRender() }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        touchedWhileGliding = scrollView.isDecelerating
        return true
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        guard !touchedWhileGliding else { return }
        let point = tap.location(in: canvas)
        guard let id = canvas.lastScene?.hitTest(pointPt: point)?.id else { return }
        screen?.handleTap(id: id, pointPt: point)
        canvas.requestRender()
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

    private func browse(_ url: URL) {
        guard presentedViewController == nil else { return }
        if ["http", "https"].contains(url.scheme?.lowercased()) {
            present(SFSafariViewController(url: url), animated: true)
        } else {
            UIApplication.shared.open(url)
        }
    }

    private static func item(_ url: URL) -> Int? {
        guard url.host() == MZClient.site.host(), url.query() == nil, url.fragment() == nil,
              url.pathComponents.count == 3, url.pathComponents[1] == "item" else { return nil }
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

    private func load() {
        producer?.cancel()
        consumer?.cancel()
        let (stream, continuation) = AsyncStream.makeStream(of: ThreadBatch.self)
        let id = story.id, width = view.bounds.width, scale = traitCollection.displayScale, now = Int(Date().timeIntervalSince1970)
        producer = Task.detached { await Self.produce(id: id, width: width, scale: scale, now: now, into: continuation) }
        consumer = Task { [weak self] in
            for await batch in stream {
                self?.screen?.receive(batch)
                self?.canvas.requestRender()
            }
        }
    }

    private nonisolated static func produce(id: Int, width: CGFloat, scale: CGFloat, now: Int, into continuation: AsyncStream<ThreadBatch>.Continuation) async {
        var layout = ThreadLayout(width: width, scale: scale, now: now)
        do {
            try await MZClient().thread(id, isolation: nil) { update in
                switch update {
                case .header(let header):
                    let body = layout.body(header.markdown)
                    continuation.yield(.body(body.ink, body.height, count: header.commentCount))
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
