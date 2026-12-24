import MZCore
#if os(macOS)
import AppKit
import ZeroKitMac
#else
import UIKit
import ZeroKitIOS
#endif
import ZeroKitCore

enum Votes {
    enum Request {
        case arrow(up: Bool, Ballot)
        case react(ReactionKind)
        case save
    }

    static let changed = Notification.Name("MZVoteChanged")
    private static var busy: Set<Int> = []
    private static let client = MZClient()

    private static func send(_ id: Int, _ action: VoteAction, csrf: String) async throws -> VoteResult? {
        try await client.vote(id, action, csrf: csrf)
    }
}

#if os(iOS)
enum Haptics {
    static func tap(_ view: UIView) { UIImpactFeedbackGenerator(style: .light, view: view).impactOccurred() }
    static func confirm(_ view: UIView) { UIImpactFeedbackGenerator(style: .medium, view: view).impactOccurred() }
    static func pick(_ view: UIView) { UISelectionFeedbackGenerator(view: view).selectionChanged() }
    static func fail(_ view: UIView) { UINotificationFeedbackGenerator(view: view).notificationOccurred(.error) }
}
#endif
extension Story {
    mutating func apply(_ result: VoteResult) {
        score = result.score
        ballot = result.ballot
        isSaved = result.isSaved ?? isSaved
        report = result.report ?? report
    }
}

extension Comment {
    mutating func apply(_ result: VoteResult) {
        score = result.score
        ballot = result.ballot
        isSaved = result.isSaved ?? isSaved
        report = result.report ?? report
        guard let reactions = result.reactions else { return }
        self.reactions = reactions
        mine = result.mine
        canReact = result.canReact
    }
}

extension CanvasViewController {
    /// Mirrors the site's inline vote forms: a confirmation before a downvote, then a toast with Undo.
    /// `done` runs once the site has answered a reaction, so its panel can close then, as on the site.
    func vote(_ id: Int, _ request: Votes.Request, done: @escaping () -> Void = {}) {
        guard case .member = Session.shared.state else {
            if case .guest = Session.shared.state { logIn() }
            return done()
        }
        guard let navigation = navigationController as? Navigation else { return done() }
        switch request {
        case .react(let kind): Votes.send(id, .react(kind), from: navigation, done: done)
        case .save: Votes.send(id, .save, from: navigation, done: done)
        case .arrow(let up, let ballot):
            switch ballot.state {
            case .open:
                if up { return Votes.send(id, .up, from: navigation) }
                confirmDownvote(cost: ballot.cost) { [weak navigation] in if let navigation { Votes.send(id, .down(cost: $0), from: navigation) } }
            case .undo: Votes.send(id, .undo, from: navigation)
            case .guest, .locked, .disabled: break
            }
        }
    }

    private func confirmDownvote(cost: Int, then down: @escaping (Int) -> Void) {
        Dialog.show(in: view.topmost, title: "Are you sure?", paragraphs: [
            [Markdown.Span(text: "Downvote spam, misleading claims or off-topic contributions. If you simply disagree, consider replying instead.")],
            [Markdown.Span(text: "This costs "), Markdown.Span(text: "\(cost) streetcred", style: .bold),
             Markdown.Span(text: " and lowers the score by 1 after 60 seconds. Undo before then for a full refund.")],
        ], actions: [Dialog.Action(title: "Cancel"), Dialog.Action(title: "Downvote · \(cost)") { down(cost) }])
    }
}

extension CanvasViewController {
    func report(_ post: Post, version: Int) {
        guard case .member = Session.shared.state, let navigation = navigationController as? Navigation else { return }
        let reasons = ReportReason.allCases
        Dialog.show(in: navigation.stage, title: post.title == nil ? "Report comment" : "Report story", paragraphs: (post.title.map { [[Markdown.Span(text: $0)]] } ?? []) + [
            [Markdown.Span(text: "Sharing private information", style: .bold),
             Markdown.Span(text: " is free to report and goes straight to the moderators. Other reports cost 1 streetcred and trigger an alert after 3 distinct reports.")],
            [Markdown.Span(text: "Contact the operator privately", link: Site.privacy("contact")), Markdown.Span(text: " to request removal of your personal data.")],
        ], actions: [Dialog.Action(title: "Cancel"), Dialog.Action(title: "Send report")],
        choice: Dialog.Choice(label: "Reason", placeholder: "Choose a reason…", options: reasons.map(\.title), title: { "Send report · " + (reasons[$0].isFree ? "Free" : "1 streetcred") }) { [weak navigation] in
            if let navigation { Votes.send(post.id, .report(reasons[$0], version: version), from: navigation) }
        }, open: { [weak self] in
            self?.browse($0)
            return true
        })
    }
}

extension Votes {
    /// Votes still inside their 60 seconds, so a late timer knows whether Undo came first.
    private static var windows: [Int: UUID] = [:]
    private static var waiting: [Int: () -> Void] = [:]

    /// Lives with the navigation rather than a page, so the toast's Undo still works after the page is gone.
    static func send(_ id: Int, _ action: VoteAction, from navigation: Navigation, done: @escaping () -> Void = {}) {
        guard case .member(let account) = Session.shared.state else { return done() }
        let epoch = Session.shared.epoch
        guard busy.insert(id).inserted else {
            // A confirmed report waits for its turn.
            if case .report = action {
                waiting[id] = { [weak navigation] in if let navigation, epoch == Session.shared.epoch { send(id, action, from: navigation) } }
            }
            return done()
        }
        let view: UIView = navigation.view, toast = navigation.toast
        switch action {
        case .down, .report: Haptics.confirm(view)
        default: Haptics.tap(view)
        }
        Task { [weak navigation] in
            defer {
                busy.remove(id)
                done()
                waiting.removeValue(forKey: id)?()
            }
            do {
                let result = try await send(id, action, csrf: account.csrf)
                guard epoch == Session.shared.epoch else { return }
                guard let result else { return toast.show("There is no vote to undo.") }
                Session.shared.update(balance: result.balance)
                publish(id, result)
                switch action {
                case .up, .down:
                    expire(id, result)
                    toast.show("Vote counts in 60s · −\(result.paid) streetcred") { [weak navigation] in
                        if let navigation { send(id, .undo, from: navigation) }
                    }
                case .undo:
                    windows[id] = nil
                    toast.show("Vote undone")
                case .save: toast.show(result.isSaved == true ? "Saved" : "Bookmark removed")
                case .report(let reason, _): toast.show(reason.isFree ? "Privacy report sent for review." : "Report sent. The score is unchanged.")
                case .react: break
                }
            } catch {
                guard epoch == Session.shared.epoch else { return }
                Haptics.fail(view)
                switch error {
                case ClientError.refused(let notice): toast.show(notice)
                case ClientError.status: toast.show("Please try again.")
                default: toast.show("Connection interrupted. Reload to check your vote.")
                }
            }
        }
    }

    private static func publish(_ id: Int, _ result: VoteResult) {
        NotificationCenter.default.post(name: changed, object: nil, userInfo: ["id": id, "result": result])
    }

    /// After 60 seconds the vote counts and Undo goes away, as a reload of the site would show.
    private static func expire(_ id: Int, _ result: VoteResult) {
        let token = UUID(), epoch = Session.shared.epoch
        windows[id] = token
        Task {
            try? await Task.sleep(for: .seconds(60))
            guard windows[id] == token, epoch == Session.shared.epoch else { return }
            windows[id] = nil
            var settled = result
            settled.ballot.state = .locked
            // The rest may have changed since.
            (settled.isSaved, settled.report, settled.reactions) = (nil, nil, nil)
            settled.score += result.ballot.mark == .down ? -1 : 1
            publish(id, settled)
        }
    }
}

/// The site's `#toast`: a night box at the bottom, with an optional Undo.
final class Toast: NSObject, ZeroKitIOSPageController {
    let canvas = try! ZeroKitIOSCanvasView { name, size, _, scale in
        MainActor.assumeIsolated { Sprites.rasterize(name, size, scale) }
    }
    private var lines: [String] = []
    private var undo: (() -> Void)?
    private var hiding: Task<Void, Never>?
    private var area = CGRect.zero
    private var zoom = Zoom(UITraitCollection.current)
    private var size: CGFloat { zoom(14) }
    private var leading: CGFloat { zoom(20) }
    private static let undoGap: CGFloat = 18

    override init() {
        super.init()
        canvas.controller = self
        canvas.rendersOnChangeOnly = true
        canvas.isHidden = true
    }

    /// The room above the home indicator, in the parent's coordinates.
    func layout(_ area: CGRect) {
        guard area != self.area else { return }
        self.area = area
        if !lines.isEmpty { place() }
    }

    func show(_ message: String, undo: (() -> Void)? = nil) {
        self.undo = undo
        zoom = Zoom(canvas.traitCollection)
        let atlas = canvas.renderContext.atlas
        let room = min(area.width * 0.9, 28 * size) - 40 - undoWidth
        lines = atlas.wrapLines(text: message, role: .regular, sizePt: size, maxWidthPt: room).map(\.text)
        place()
        canvas.isHidden = false
        canvas.isUserInteractionEnabled = undo != nil
        canvas.requestRender()
        UIAccessibility.post(notification: .announcement, argument: message)
        hiding?.cancel()
        hiding = Task {
            try? await Task.sleep(for: .seconds(7))
            if !Task.isCancelled { hide() }
        }
    }

    private func hide() {
        hiding?.cancel()
        canvas.isHidden = true
        lines = []
        undo = nil
    }

    private var undoWidth: CGFloat { undo == nil ? 0 : Self.undoGap + canvas.renderContext.atlas.measureWidth(text: "Undo", role: .regular, sizePt: size) }

    private func place() {
        let atlas = canvas.renderContext.atlas
        let text = lines.map { atlas.measureWidth(text: $0, role: .regular, sizePt: size) }.max() ?? 0
        let box = CGSize(width: ceil(text + undoWidth + 40), height: CGFloat(lines.count) * leading + 24)
        canvas.frame = CGRect(x: area.midX - box.width / 2, y: area.maxY - 20 - box.height, width: box.width + 3, height: box.height + 3)
        canvas.layoutIfNeeded()
    }

    func step(dt: Float, viewportPt: CGSize, safeArea: UIEdgeInsets, now: CFTimeInterval) -> Bool { false }

    func buildScene(ctx: RenderContext, viewportPt: CGSize, safeArea: UIEdgeInsets, scale: Float, isLightMode: Bool, activeTouchPt: CGPoint?, pressedID: String?) {
        let theme: Theme = isLightMode ? .light : .dark
        let pen = Pen(ctx: ctx, theme: theme, pressed: pressedID)
        ctx.clearColor = theme.paper
        let box = CGRect(x: 0, y: 0, width: viewportPt.width - 3, height: viewportPt.height - 3)
        pen.fill(box.offsetBy(dx: 3, dy: 3), theme.active)
        pen.fill(box, Theme.night)
        for (n, line) in lines.enumerated() {
            pen.text(line, x: 20, middle: 12 + (CGFloat(n) + 0.5) * leading, .regular, size, Color(0xffffff))
        }
        pen.hit("toast", box, role: .staticText, label: lines.joined(separator: " "), isInteractive: false)
        guard undo != nil else { return }
        let width = canvas.renderContext.atlas.measureWidth(text: "Undo", role: .regular, sizePt: size), x = box.maxX - 20 - width
        pen.text("Undo", x: x, middle: box.midY, .regular, size, Theme.sun)
        pen.hit("undo", CGRect(x: x - 10, y: 0, width: width + 30, height: box.height), label: "Undo", radius: 0, tint: Theme.nightText)
    }

    func handleTap(id: String, pointPt: CGPoint) {
        guard id == "undo", let undo else { return }
        hide()
        undo()
    }
}
