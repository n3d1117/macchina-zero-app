import MZCore
import UIKit
import WebKit

/// The site's own page, to log in or for what the app leaves to it.
final class LoginViewController: UIViewController, WKNavigationDelegate, WKHTTPCookieStoreObserver {
    private let webView: WKWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        return WKWebView(frame: .zero, configuration: configuration)
    }()
    private var cookies: WKHTTPCookieStore { webView.configuration.websiteDataStore.httpCookieStore }
    private var isDone = false
    /// Nil to log in.
    private let path: String?
    private let closed: () -> Void
    /// The session the page was opened with, or the last one it gave back.
    private var sent: String?
    private let epoch = Session.shared.epoch

    init(_ path: String? = nil, closed: @escaping () -> Void = {}) {
        self.path = path
        self.closed = closed
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() { view = webView }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Macchina Zero"
        isModalInPresentation = true
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.closed()
            self?.dismiss(animated: true)
        })
        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = UIColor { traits in
            let paper = (traits.userInterfaceStyle == .dark ? Theme.dark : Theme.light).paper
            return UIColor(red: CGFloat(paper.x), green: CGFloat(paper.y), blue: CGFloat(paper.z), alpha: 1)
        }
        guard let path, let url = URL(string: path, relativeTo: MZClient.site), let cookie = Session.shared.cookie else {
            cookies.add(self)
            webView.load(URLRequest(url: MZClient.site.appending(path: "login")))
            return
        }
        sent = cookie.value
        Task {
            await cookies.setCookie(cookie)
            cookies.add(self)
            webView.load(URLRequest(url: url))
        }
    }

    private func check() {
        cookies.getAllCookies { [weak self] all in
            guard let self, !isDone else { return }
            let cookie = all.first { $0.name == MZClient.sessionCookie && !$0.value.isEmpty }
            guard path == nil else {
                guard epoch == Session.shared.epoch else { return }
                if let cookie {
                    guard cookie.value != sent else { return }
                    sent = cookie.value
                    return Session.shared.renew(cookie)
                }
                isDone = true
                return Session.shared.ended()
            }
            guard let cookie else { return }
            isDone = true
            Session.shared.logIn(cookie)
            dismiss(animated: true)
        }
    }

    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) { check() }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { check() }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, ["http", "https", "tg"].contains(url.scheme?.lowercased()) else { return .allow }
        if url.host() != MZClient.site.host() {
            await UIApplication.shared.open(url)
            return .cancel
        }
        if action.targetFrame == nil {
            webView.load(action.request)
            return .cancel
        }
        return .allow
    }
}
