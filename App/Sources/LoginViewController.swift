import MZCore
import UIKit
import WebKit

final class LoginViewController: UIViewController, WKNavigationDelegate, WKHTTPCookieStoreObserver {
    private let webView: WKWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        return WKWebView(frame: .zero, configuration: configuration)
    }()
    private var cookies: WKHTTPCookieStore { webView.configuration.websiteDataStore.httpCookieStore }
    private var isDone = false

    override func loadView() { view = webView }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Macchina Zero"
        isModalInPresentation = true
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = UIColor { traits in
            let paper = (traits.userInterfaceStyle == .dark ? Theme.dark : Theme.light).paper
            return UIColor(red: CGFloat(paper.x), green: CGFloat(paper.y), blue: CGFloat(paper.z), alpha: 1)
        }
        cookies.add(self)
        webView.load(URLRequest(url: MZClient.site.appending(path: "login")))
    }

    private func check() {
        cookies.getAllCookies { [weak self] all in
            guard let self, !isDone, let cookie = all.first(where: { $0.name == MZClient.sessionCookie && !$0.value.isEmpty }) else { return }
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
