import MZCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

final class Session {
    enum State {
        case guest, pending
        case member(Account)
    }

    enum Mining { case solving, earned(Int) }

    static let shared = Session()
    private static let limit = 100

    private(set) var state = State.guest {
        didSet {
            changed()
            let name: String? = switch state {
            case .guest: ""
            case .pending: nil
            case .member(let account): account.name
            }
            guard let name, name != viewer else { return }
            if viewer != nil { NotificationCenter.default.post(name: Self.viewerChanged, object: nil) }
            viewer = name
        }
    }
    /// Posted when someone else is reading, so pages reload the votes and reactions that belong to the viewer.
    static let viewerChanged = Notification.Name("MZViewerChanged")
    /// The member's name, empty for a guest, once known.
    private var viewer: String?
    /// Whether the member has earned all they can today, as the last discussion said.
    var isLimited = false
    private(set) var mining: Mining? { didSet { changed() } }
    private let client = MZClient()
    private var changed: () -> Void = {}
    private var isReading: () -> Bool = { false }
    private var activity = Date.now
    private var isBusy = false
    private var ticking: Task<Void, Never>?

    var cookie: HTTPCookie? { HTTPCookieStorage.shared.cookies(for: MZClient.site)?.first { $0.name == MZClient.sessionCookie } }
    /// Changes with every login and logout, so late pages from another session can be told apart. The cookie can't: the server replaces it daily.
    private(set) var epoch = 0
    private var solving: Task<String?, Never>?

    private init() { if cookie != nil { state = .pending } }

    func start(isReading: @escaping () -> Bool, changed: @escaping () -> Void) {
        self.isReading = isReading
        self.changed = changed
        tick()
    }

    private func tick() {
        ticking?.cancel()
        ticking = Task {
            var ticks = 0
            while true {
                try? await Task.sleep(for: .seconds(30))
                if Task.isCancelled { return }
                ticks += 1
                if ticks.isMultiple(of: 2) { Task { await countReplies() } }
                Task {
                    if case .pending = state { await refresh() }
                    await pulse()
                }
            }
        }
    }

    private func countReplies() async {
        guard isReading(), case .member(let account) = state else { return }
        let epoch = epoch
        guard let unread = try? await client.markRead([], csrf: account.csrf), epoch == self.epoch else { return }
        update(unread: unread)
    }

    func touch() { activity = .now }

    /// Every page, and every return to one, starts with a check of its own, like a page load on the site.
    func opened() {
        touch()
        tick()
        Task { await pulse() }
        Task { await countReplies() }
    }

    // MARK: Account

    func logIn(_ cookie: HTTPCookie) {
        forget()
        HTTPCookieStorage.shared.setCookie(cookie)
        state = .pending
        Task { await refresh() }
    }

    func logOut() {
        StoryForm.forget()
        FormViewController.forget()
        guard case .member(let account) = state, let cookie else { return forget() }
        forget()
        Task { try? await MZClient(cookies: nil).logOut(csrf: account.csrf, session: cookie.value) }
    }

    /// Keeps the cookie the site replaced on one of its own pages.
    func renew(_ cookie: HTTPCookie) {
        if self.cookie != nil, self.cookie?.value != cookie.value { HTTPCookieStorage.shared.setCookie(cookie) }
    }

    /// The site has already ended this session.
    func ended() {
        StoryForm.forget()
        FormViewController.forget()
        forget()
    }

    private func forget() {
        epoch += 1
        solving?.cancel()
        Composer.forget()
        AccountViewController.forget()
        if let cookie { HTTPCookieStorage.shared.deleteCookie(cookie) }
        state = .guest
        mining = nil
    }

    func receive(_ viewer: Viewer, from epoch: Int) {
        guard epoch == self.epoch else { return }
        let wasGuest = if case .guest = state { true } else { false }
        switch viewer {
        case .guest: if !wasGuest { forget() }
        case .member(let account):
            guard !wasGuest else { return }
            let isNew = if case .member = state { false } else { true }
            state = .member(account)
            if isNew { Task { await pulse() } }
        }
    }

    func follow(_ name: String, _ follows: Bool) {
        guard case .member(var account) = state else { return }
        account.followed.removeAll { $0 == name }
        if follows { account.followed.append(name) }
        state = .member(account)
    }

    func update(balance: Int) {
        guard case .member(var account) = state, account.balance != balance else { return }
        account.balance = balance
        state = .member(account)
    }

    func update(unread: Int) {
        guard case .member(var account) = state, account.unread != unread else { return }
        account.unread = unread
        state = .member(account)
    }

    func refresh() async {
        let epoch = epoch
        if let html = try? await client.load("/"), let viewer = try? MZParser.viewer(html) { receive(viewer, from: epoch) }
    }

    // MARK: Streetcred

    private func show(_ earned: Int) {
        mining = .earned(earned)
        Task {
            try? await Task.sleep(for: .seconds(4))
            if case .earned = mining { mining = nil }
        }
    }

    /// Same rules as the site: only while the app is in front and was touched or scrolled in the last 90 seconds.
    private func pulse() async {
        guard !isBusy, isReading(), activity.timeIntervalSinceNow > -90 else { return }
        isBusy = true
        defer { isBusy = false }
        let epoch = epoch
        guard case .member(let account) = state, account.balance < Self.limit - account.held else { return }
        do {
            guard let challenge = try await client.reading(csrf: account.csrf), isReading(), epoch == self.epoch else { return }
            mining = .solving
            let solving = Task { await challenge.solve() }
            self.solving = solving
            guard let proof = await solving.value, epoch == self.epoch else { return mining = nil }
            let credit = try await client.claim(challenge, proof: proof, csrf: account.csrf)
            guard case .member(var current) = state, epoch == self.epoch else { return mining = nil }
            current.balance = credit.balance
            state = .member(current)
            guard credit.earned > 0 else { return mining = nil }
            show(credit.earned)
            UIAccessibility.post(notification: .announcement, argument: "Earned \(credit.earned) streetcred")
        } catch {
            mining = nil
            if case ClientError.status(401) = error { await refresh() }
            if case ClientError.status(403) = error { await refresh() }
        }
    }
}
