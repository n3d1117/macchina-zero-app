import MZCore
import UIKit
import ZeroKitIOS

final class HomeViewController: UIViewController, UIScrollViewDelegate {
    private let canvas = try! ZeroKitIOSCanvasView { name, size, _, scale in
        MainActor.assumeIsolated { Sprites.rasterize(name, size, scale) }
    }
    private let scrollView = UIScrollView()
    private lazy var screen = HomeScreen(atlas: canvas.renderContext.atlas, scale: traitCollection.displayScale, scrollView: scrollView)
    private let client = MZClient()
    private var loading: Task<Void, Never>?
    private var hasAppeared = false

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func loadView() { view = canvas }

    override func viewDidLoad() {
        super.viewDidLoad()
        canvas.controller = screen
        scrollView.delegate = self
        scrollView.alwaysBounceVertical = true
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.automaticallyAdjustsScrollIndicatorInsets = false
        scrollView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        view.addSubview(scrollView)
        screen.loadNext = { [weak self] path in self?.load(path) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scrollView.frame = view.bounds
        scrollView.verticalScrollIndicatorInsets = view.safeAreaInsets
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { canvas.requestRender() }
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { screen.retry() }
    @objc private func tapped() { screen.retry() }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        guard !hasAppeared else { return }
        hasAppeared = true
        Task {
            await screen.loadMasthead(width: view.bounds.width, scale: traitCollection.displayScale)
            canvas.requestRender()
        }
        load("/")
    }

    private func load(_ path: String) {
        guard loading == nil else { return }
        let width = view.bounds.width, scale = traitCollection.displayScale
        loading = Task {
            do {
                let page = try await client.feed(path)
                screen.append(await HomeScreen.layout(page, width: width, scale: scale), next: page.next)
            } catch {
                screen.fail()
            }
            loading = nil
            canvas.requestRender()
        }
    }
}
