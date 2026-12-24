import MZCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import ZeroKitCore

/// The site's account page: the avatar editor, the public profile, recent streetcred and security.
final class AccountScreen: CanvasPage {
    private struct Tap {
        let id, label: String
        let rect: CGRect
        var role = AXRole.link
        var value: String?
        var isSelected = false
        var radius: Float = 4
    }

    var act: (String) -> Void = { _ in }
    var go: (URL) -> Void = { _ in }
    var zoom: Zoom { didSet { needsLayout = true } }
    var hasFailed = false { didSet { needsLayout = true } }
    var page: AccountPage? { didSet { needsLayout = true } }
    var editor: AvatarEditor? { didSet { needsLayout = true } }
    var isEditing = false {
        didSet {
            for view in editor?.views ?? [] { view.alpha = isEditing ? 1 : 0 }
            if let editor { editor.easel.isUserInteractionEnabled = isEditing && !editor.isSaving }
            needsLayout = true
        }
    }
    let bio = TextArea(), website = TextArea()
    /// The form being sent.
    var busy: String? { didSet { needsLayout = true } }
    private(set) var opened: Set<String> = [] { didSet { needsLayout = true } }
    /// How often each section was closed.
    private(set) var closings: [String: Int] = [:]
    let keys = ["telegram", "rotate", "export", "everywhere"].reduce(into: [String: KeyField]()) { $0[$1] = KeyField(label: $1 == "export" ? "Access key" : "Current access key") }
    let code = KeyField(label: "Telegram code", isCode: true)
    var offer: KeyOffer? { didSet { needsLayout = true } }
    var hasSavedKey = false { didSet { needsLayout = true } }
    var telegram: TelegramLink? { didSet { needsLayout = true } }

    private let scrollView: UIScrollView
    private var form: FormLayout?
    private var icons: [(icon: Icon, size: CGFloat, center: CGPoint, tone: StoryRow.Tone)] = []
    private var coins: [CGPoint] = []
    private var taps: [Tap] = []
    private var portrait: CGRect?
    private var table: (table: LedgerTable, top: CGFloat)?
    private(set) var editorTop: CGFloat = 0
    /// Where the form around each field ends, with its button.
    private var ends: [ObjectIdentifier: CGFloat] = [:]
    private var sections: [String: ClosedRange<CGFloat>] = [:]
    private var origin: CGFloat = 0
    private var width: CGFloat = 0
    private var needsLayout = true

    init(zoom: Zoom, scrollView: UIScrollView) {
        self.zoom = zoom
        self.scrollView = scrollView
        bio.placeholder = "A little about you"
        bio.limit = 320
        bio.isSingleLine = true
        #if os(iOS)
        bio.returnKeyType = .next
        #endif
        bio.submitted = { [weak self] in _ = self?.website.focus() }
        bio.name("Bio")
        bio.identify("account.bio")
        website.placeholder = "https://example.org"
        website.limit = 2048
        website.isSingleLine = true
        #if os(iOS)
        website.keyboardType = .URL
        website.textContentType = .URL
        website.autocorrectionType = .no
        website.autocapitalizationType = .none
        #endif
        website.name("Website")
        website.identify("account.website")
        #if os(iOS)
        website.returnKeyType = .done
        #endif
        code.limit = 8
        // The number pad has no return key.
        code.edited = { [weak self] in
            if let self, code.content.count == 8, let key = keys["telegram"], key.content.isEmpty { key.focus() }
        }
        for (id, key) in keys { key.identify("account.key." + id) }
        for field in fields { field.isHidden = true }
    }

    var fields: [any FormField] { [bio, website, code] + keys.values.map { $0 as any FormField } }

    func setNeedsLayout() { needsLayout = true }

    /// In the scroll view's coordinates.
    func end(of field: any FormField) -> CGFloat? { ends[ObjectIdentifier(field)].map { origin + $0 } }
    func section(_ id: String) -> ClosedRange<CGFloat>? { sections[id].map { origin + $0.lowerBound...origin + $0.upperBound } }

    private func close(_ form: FormLayout, at y: CGFloat) {
        for (field, _) in form.fields where ends[ObjectIdentifier(field)] == nil { ends[ObjectIdentifier(field)] = y }
    }

    /// Closing a section also drops a key or a link that was still waiting, which may have expired.
    func toggle(_ id: String) {
        scrollView.endEditing(true)
        guard opened.remove(id) != nil else {
            opened.insert(id)
            return
        }
        closings[id, default: 0] += 1
        keys[id]?.text = nil
        switch id {
        case "rotate": (offer, hasSavedKey) = (nil, false)
        case "telegram":
            telegram = nil
            code.text = nil
        default: break
        }
    }

    func shut(_ id: String) {
        opened.remove(id)
        keys[id]?.text = nil
    }

    // MARK: Profile

    /// The bio as the site stores it.
    var bioText: String { bio.content.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    /// The site only takes full addresses, which are tedious to type here.
    var websiteText: String {
        let text = website.content.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || text.contains("://") ? text : "https://" + text
    }

    private var websiteLabel: String? {
        guard let url = URL(string: websiteText), url.scheme?.lowercased() == "https", url.user() == nil, url.password() == nil, let host = url.host(), !host.isEmpty else { return nil }
        var path = url.path(percentEncoded: true)
        if path.isEmpty { path = "/" }
        if path.count > 35 { path = String(path.prefix(34)) + "…" }
        return host.lowercased() + (url.port.map { $0 == 443 ? "" : ":\($0)" } ?? "") + path
    }

    // MARK: Layout

    private var top: CGFloat { Pen.toolbarHeight(zoom, community: false, tabs: false) }
    var button: CGFloat { (zoom(14) * 1.35 + 20).rounded() }

    private func build(_ page: AccountPage, _ width: CGFloat) -> FormLayout {
        var form = FormLayout(zoom, x: zoom.gutter, width: zoom.column(width))
        (icons, coins, taps, portrait, table) = ([], [], [], nil, nil)
        (ends, sections) = ([:], [:])
        form.flow.y = 17
        heading(&form)
        overview(page, &form)
        editorTop = form.flow.y
        if isEditing, let editor {
            editor.layout(x: form.x, width: form.width, zoom: zoom)
            form.flow.y += editor.height + 21
        }
        if !page.moderation.isEmpty {
            title("Moderation", &form)
            form.flow.y += 8
            links(page.moderation.enumerated().map { ("moderation.\($0)", nil, $1.title) }, &form)
            form.flow.y += 18
            form.box(CGRect(x: form.x, y: form.flow.y, width: form.width, height: 1), .line)
            form.flow.y += 21
        }
        profile(page, &form)
        section(&form)
        streetcred(page, &form)
        section(&form)
        security(page, &form)
        form.flow.y += 46
        return form
    }

    private func section(_ form: inout FormLayout) {
        form.flow.y += 23
        form.box(CGRect(x: form.x, y: form.flow.y, width: form.width, height: 1), .border)
        form.flow.y += 19
    }

    private func title(_ text: String, _ form: inout FormLayout) { form.text(text, size: 17, leading: 23, font: .bold, role: .heading) }

    private func words(_ text: String, tone: StoryRow.Tone = .ink, _ form: inout FormLayout) { form.text(text, size: 14, leading: 21, tone: tone) }
    private func small(_ text: String, _ form: inout FormLayout) { form.text(text, size: 13, leading: 19.5, tone: .muted) }

    private func label(_ text: String, _ form: inout FormLayout) {
        form.piece(text, x: form.x, middle: form.flow.y + zoom(21) / 2, .semibold, zoom(14), .ink)
        form.flow.y += zoom(21) + 5
    }

    /// A row of links that wraps, from the left or against the right edge.
    private func links(_ items: [(id: String, icon: Icon?, title: String)], _ form: inout FormLayout) {
        let size = zoom.bar(14), line = zoom.bar(21), side = zoom.icon(16), end = form.x + form.width
        var x = form.x
        for item in items {
            let room = form.width - (item.icon == nil ? 0 : side + 6), title = Fonts.fit(item.title, .medium, size, in: room)
            let wide = (item.icon == nil ? 0 : side + 6) + Fonts.width(title, .medium, size)
            if x > form.x, x + wide > end {
                x = form.x
                form.flow.y += line + 8
            }
            let middle = form.flow.y + line / 2
            if let icon = item.icon { icons.append((icon, side, CGPoint(x: x + side / 2, y: middle), .active)) }
            form.piece(title, x: x + (item.icon == nil ? 0 : side + 6), middle: middle, .medium, size, .active)
            taps.append(Tap(id: item.id, label: item.title, rect: CGRect(x: x - 6, y: middle - line / 2 - 8, width: wide + 12, height: line + 16)))
            x += wide + 15
        }
        form.flow.y += line
    }

    private func heading(_ form: inout FormLayout) {
        let items: [(id: String, icon: Icon?, title: String)] = [("saved", .save, "Saved"), ("replies", .mail, "Replies"), ("posts", .bubble, "Your posts")]
        let top = form.flow.y, line = zoom(28.6), size = zoom.bar(14)
        let wide = items.map { zoom.icon(16) + 6 + Fonts.width($0.title, .medium, size) }.reduce(0, +) + 30
        form.text("Account", size: 22, leading: 28.6, font: .bold, role: .heading)
        if Fonts.width("Account", .bold, zoom(22)) + 20 + wide <= form.width {
            var row = FormLayout(zoom, x: form.x + form.width - wide, width: wide + 1)
            row.flow.y = top + (line - zoom.bar(21)) / 2
            links(items, &row)
            form.flow.ink.texts += row.flow.ink.texts
        } else {
            form.flow.y += 12
            links(items, &form)
        }
        form.flow.y += 15
    }

    private func overview(_ page: AccountPage, _ form: inout FormLayout) {
        let top = form.flow.y, side = zoom.icon(48), x = form.x + 12 + side + 10, end = form.x + form.width - 12, line = zoom(20), size = zoom(17), box = form.flow.ink.boxes.count
        form.box(.zero, .tint)
        portrait = CGRect(x: form.x + 12, y: top + 12, width: side, height: side)
        let balance = String(page.balance), mono = zoom(15), coin = zoom.icon(16), extra = 10 + Fonts.width(balance, .monoMedium, mono) + 5 + coin
        let name = Fonts.fit(page.name, .semibold, size, in: end - x - extra), middle = top + 12 + line / 2
        form.piece(name, x: x, middle: middle, .semibold, size, .ink)
        let after = x + Fonts.width(name, .semibold, size)
        form.piece(balance, x: after + 10, middle: middle, .monoMedium, mono, .ink)
        coins.append(CGPoint(x: after + extra - coin / 2, y: middle))
        taps.append(Tap(id: "profile", label: page.name, rect: CGRect(x: form.x + 12, y: top + 8, width: after - form.x - 6, height: line + 6)))
        form.flow.y = top + 12 + line
        if page.drawing == nil {
            var flow = Flow(zoom)
            flow.y = form.flow.y + 4
            let note = "A moderator disabled avatar editing."
            flow.line([Markdown.Span(text: note)], x: x, width: end - x, tone: .muted, size: 13, leading: 19.5)
            form.flow.ink.texts += flow.ink.texts
            taps.append(Tap(id: "note", label: note, rect: CGRect(x: x, y: form.flow.y, width: end - x, height: flow.y - form.flow.y), role: .staticText))
            form.flow.y = flow.y
        } else {
            let title = isEditing ? "Hide editor" : "Edit avatar", height = zoom(28.5), w = Fonts.width(title, .monoMedium, zoom(14))
            form.piece(title, x: x, middle: form.flow.y + height / 2, .monoMedium, zoom(14), .active)
            taps.append(Tap(id: "edit", label: title, rect: CGRect(x: x - 8, y: form.flow.y - 2, width: w + 16, height: height + 12), role: .button, value: isEditing ? "expanded" : "collapsed"))
            form.flow.y += height
        }
        form.flow.y = max(form.flow.y, top + 12 + side)
        if !page.notices.isEmpty {
            form.flow.y += 12
            var row = FormLayout(zoom, x: form.x + 12, width: form.width - 24)
            row.flow.y = form.flow.y
            links(page.notices.enumerated().map { ("notice.\($0)", nil, $1.title) }, &row)
            form.flow.ink.texts += row.flow.ink.texts
            form.flow.y = row.flow.y
        }
        form.flow.y += 12
        form.flow.ink.boxes[box].rect = CGRect(x: form.x, y: top, width: form.width, height: form.flow.y - top)
        form.flow.y += 20
    }

    private func profile(_ page: AccountPage, _ form: inout FormLayout) {
        title("Public profile", &form)
        form.flow.y += 16
        guard page.profile != nil else { return words("Profile editing has been disabled by a moderator.", &form) }
        let text = bioText, count = "\(text.unicodeScalars.count) / 160", size = zoom(13)
        form.piece(count, x: form.x + form.width - Fonts.width(count, .regular, size), middle: form.flow.y + zoom(21) / 2, .regular, size, text.unicodeScalars.count > 160 ? .voted : .muted)
        label("Bio", &form)
        bio.style(zoom)
        form.field(bio, height: max(70, zoom(16) * 1.45 * 2 + 20, bio.fitted(form.width)))
        form.flow.y += 14
        label("Website", &form)
        website.style(zoom)
        form.field(website, height: max(zoom(16) * 1.45 + 20, website.fitted(form.width)))
        form.flow.y += 14
        small("Both fields are public and optional. Clear either field and save to remove it.", &form)
        form.flow.y += 14
        let site = websiteLabel, above = form.flow.y
        if !text.isEmpty || site != nil {
            let top = form.flow.y, box = form.flow.ink.boxes.count
            form.box(.zero, .tint)
            form.flow.y += 10
            var flow = Flow(zoom)
            flow.y = form.flow.y
            flow.line([Markdown.Span(text: page.name)], x: form.x + 17, width: form.width - 31, role: .semibold, size: 14, leading: 21)
            flow.y += 3
            if !text.isEmpty { flow.line([Markdown.Span(text: text)], x: form.x + 17, width: form.width - 31, size: 14, leading: 21) }
            flow.y += 3
            if let site { flow.line([Markdown.Span(text: site)], x: form.x + 17, width: form.width - 31, tone: .active, size: 14, leading: 21) }
            form.flow.ink.texts += flow.ink.texts
            form.flow.y = flow.y + 10
            let rect = CGRect(x: form.x, y: top, width: form.width, height: form.flow.y - top)
            form.flow.ink.boxes[box].rect = rect
            form.box(CGRect(x: form.x, y: top, width: 3, height: rect.height), .active)
            taps.append(Tap(id: "preview", label: "Preview: " + [page.name, text, site ?? ""].filter { !$0.isEmpty }.joined(separator: ", "), rect: rect, role: .staticText))
            form.flow.y += 14
        }
        // The preview's room is kept, so the page stays still as it appears.
        let spare = max(0, zoom(21) * 3 + 40 - (form.flow.y - above))
        let save = Control(id: "profile.save", title: "Save profile", isEnabled: busy == nil), wide = min(save.width(zoom), form.width - 2)
        form.control(save, x: form.x, width: wide, height: button)
        let view = "View profile", w = Fonts.width(view, .regular, zoom(14))
        if form.x + wide + 16 + w <= form.x + form.width {
            form.link("profile.view", view, x: form.x + wide + 16, middle: form.flow.y + button / 2, size: zoom(14))
            form.flow.y += button
        } else {
            form.flow.y += button + 7
            form.link("profile.view", view, x: form.x, middle: form.flow.y + zoom(21) / 2, size: zoom(14))
            form.flow.y += zoom(21)
        }
        form.flow.y += 2
        close(form, at: form.flow.y + spare)
    }

    private func streetcred(_ page: AccountPage, _ form: inout FormLayout) {
        func site(_ path: String) -> URL? { URL(string: path, relativeTo: MZClient.site)?.absoluteURL }
        func text(_ spans: [Markdown.Span]) {
            form.flow.y += 15
            form.text(spans, size: 14, leading: 21)
        }
        title("Recent streetcred", &form)
        form.flow.y += 15
        let top = form.flow.y, ledger = page.ledger
        coins.append(form.flow.earned(ledger, x: form.x, width: form.width))
        taps.append(Tap(id: "earned", label: "Earned today \(ledger.earned) of \(ledger.limit) streetcred. " + (ledger.isLimited ? "Daily limit reached. " : "") + "Resets at midnight UTC.",
                        rect: CGRect(x: form.x, y: top, width: form.width, height: form.flow.y - top), role: .staticText))
        form.flow.y += 15
        if ledger.entries.isEmpty {
            words("No transactions recorded yet.", &form)
        } else {
            let table = LedgerTable(ledger.entries, x: form.x, width: form.width, zoom: zoom, now: Int(Date().timeIntervalSince1970))
            self.table = (table, form.flow.y)
            form.flow.y += table.height
        }
        text([Markdown.Span(text: "View full history →", link: site("account/streetcred")), Markdown.Span(text: "     "), Markdown.Span(text: "How streetcred works", link: site("about#streetcred"))])
        if page.balance == 0, !ledger.isLimited {
            text([Markdown.Span(text: "Read a feed or discussion to "), Markdown.Span(text: "mine streetcred", link: site("about#mining")),
                  Markdown.Span(text: ". After ten minutes of active reading, you can earn up to 5 streetcred.")])
        }
        if page.held > 0 {
            text([Markdown.Span(text: "Another \(page.held) streetcred is held for "), Markdown.Span(text: "community proposals", link: site("communities")), Markdown.Span(text: ". It counts toward your balance limits.")])
        }
        if page.hasWelcomeGift { text([Markdown.Span(text: "You received a one-time welcome gift of 42 streetcred from our first users.")]) }
        if page.isFounder {
            form.flow.y += 15
            links([("send", nil, "Send streetcred")], &form)
        }
        form.flow.y += 15
    }

    // MARK: Security

    private func security(_ page: AccountPage, _ form: inout FormLayout) {
        title("Security and data", &form)
        form.flow.y += 5
        switch page.telegram {
        case .unavailable: break
        case .linked:
            disclosure("telegram", "Telegram recovery · linked", &form) { form in
                words("If you lose your key, send /recover in your linked private chat. Disconnecting removes that option.", &form)
                key("telegram", &form)
                control("telegram.unlink", "Disconnect Telegram", &form)
            }
        case .available:
            disclosure("telegram", "Set up Telegram recovery", &form) { form in
                guard let telegram else {
                    words("Optional. Anyone with access to the linked private chat could replace your key. We keep a keyed hash of the chat ID. We never need a phone number or Telegram username.", &form)
                    return control("telegram.link", "Link Telegram", &form)
                }
                form.text([Markdown.Span(text: "Open "), Markdown.Span(text: "@\(telegram.bot) in Telegram", link: URL(string: "https://t.me/\(telegram.bot)?start=\(telegram.secret)")),
                           Markdown.Span(text: " and press "), Markdown.Span(text: "Start", style: .bold), Markdown.Span(text: ". Keep this page open.")], size: 14, leading: 21)
                form.flow.y += 14
                words("No code? Send this entire command in your private chat with @\(telegram.bot).", &form)
                secret("/start " + telegram.secret, id: "telegram.copy", copy: "Copy command", &form)
                small("The link and command work once, for ten minutes. Don’t share them. Never send your access key to the bot.", &form)
                form.flow.y += 14
                words("Return here with the eight-digit code. Enter your access key only on this page.", &form)
                form.flow.y += 14
                label("Telegram code", &form)
                form.field(code, height: zoom(16) * 1.45 + 20)
                form.flow.y += 6
                small("Eight digits. The code expires in five minutes.", &form)
                key("telegram", &form)
                control("telegram.confirm", "Confirm Telegram link", &form)
            }
        }
        disclosure("rotate", "Replace access key", &form) { form in
            guard let offer else {
                words("Save the new key on the next screen. Confirming it signs out every other session."
                    + (page.telegram == .linked ? " Telegram recovery stays linked. Disconnect it first if you don’t recognize it." : ""), &form)
                key("rotate", &form)
                return control("rotate.new", "Get a new key", &form)
            }
            form.text([Markdown.Span(text: "You’ll need this key to log in as "), Markdown.Span(text: page.name, style: .bold), Markdown.Span(text: ". Save it in your password manager. We can’t show it again.")], size: 14, leading: 21)
            secret(offer.key, id: "rotate.copy", copy: "Copy key", &form)
            let side = zoom.icon(18), line = zoom(21), top = form.flow.y, title = "I’ve saved my access key"
            let box = CGRect(x: form.x, y: top + (line - side) / 2, width: side, height: side)
            form.box(box, hasSavedKey ? .active : .border)
            if hasSavedKey { icons.append((.check, side - 4, CGPoint(x: box.midX, y: box.midY), .paper)) } else { form.box(box.insetBy(dx: 1, dy: 1), .paper) }
            var flow = Flow(zoom)
            flow.y = top
            flow.line([Markdown.Span(text: title)], x: box.maxX + 8, width: form.x + form.width - box.maxX - 8, role: .semibold, size: 14, leading: 21)
            form.flow.ink.texts += flow.ink.texts
            taps.append(Tap(id: "rotate.saved", label: title, rect: CGRect(x: form.x - 4, y: top - 8, width: min(side + 16 + Fonts.width(title, .semibold, zoom(14)), form.width + 8), height: flow.y - top + 16), role: .button, value: hasSavedKey ? "checked" : "unchecked"))
            form.flow.y = flow.y
            control("rotate.confirm", "Save key and stay signed in", isEnabled: hasSavedKey, &form)
            form.flow.y += 14
            small("Continue to replace your current key and sign out other sessions. Confirm within 15 minutes.", &form)
        }
        disclosure("export", "Download your data", &form) { form in
            words("Get a private JSON file with your profile, settings, published posts and comments, subscriptions, bookmarks, unread reply IDs and recent streetcred history. Timestamps are Unix seconds.", &form)
            key("export", &form)
            control("export.get", "Download my data", &form)
        }
        disclosure("everywhere", "Log out everywhere", &form) { form in
            small("End every session, including this one. Your access key will still work.", &form)
            key("everywhere", &form)
            control("everywhere.end", "Log out everywhere", isSecondary: true, &form)
        }
        form.flow.y += 18
        let logOut = Control(id: "logout", title: "Log out", isSecondary: true), size = zoom(14), delete = "Delete account…", w = Fonts.width(delete, .regular, size), wide = logOut.width(zoom)
        form.control(logOut, x: form.x, width: wide, height: button)
        var x = form.x + form.width - w, middle = form.flow.y + button / 2
        form.flow.y += button + 2
        if x < form.x + wide + 16 {
            (x, middle) = (form.x, form.flow.y + 14 + zoom(21) / 2)
            form.flow.y += 14 + zoom(21)
        }
        form.piece(delete, x: x, middle: middle, .regular, size, .voted)
        taps.append(Tap(id: "delete", label: delete, rect: CGRect(x: x - 6, y: middle - 20, width: w + 12, height: 40)))
    }

    private func disclosure(_ id: String, _ title: String, _ form: inout FormLayout, _ content: (inout FormLayout) -> Void) {
        let isOpen = opened.contains(id), side = zoom.icon(10), indent = side + 5, top = form.flow.y
        var flow = Flow(zoom)
        flow.y = top + 12
        flow.line([Markdown.Span(text: title)], x: form.x + indent, width: form.width - indent, tone: .active, role: .medium, size: 14, leading: 21)
        form.flow.ink.texts += flow.ink.texts
        icons.append((isOpen ? .opened : .closed, side, CGPoint(x: form.x + side / 2, y: top + 12 + zoom(21) / 2), .active))
        form.flow.y = flow.y + 12
        taps.append(Tap(id: "open." + id, label: title, rect: CGRect(x: form.x, y: top, width: form.width, height: form.flow.y - top), role: .button, value: isOpen ? "expanded" : "collapsed", radius: 0))
        if isOpen {
            content(&form)
            form.flow.y += 22
        }
        sections[id] = top...form.flow.y
        form.box(CGRect(x: form.x, y: form.flow.y, width: form.width, height: 1), .line)
        form.flow.y += 1
    }

    private func key(_ id: String, _ form: inout FormLayout) {
        guard let field = keys[id] else { return }
        form.flow.y += 14
        label(field.label, &form)
        form.field(field, height: zoom(16) * 1.45 + 20)
    }

    private func control(_ id: String, _ title: String, isSecondary: Bool = false, isEnabled: Bool = true, _ form: inout FormLayout) {
        let control = Control(id: id, title: title, isSecondary: isSecondary, isEnabled: isEnabled && busy == nil)
        form.flow.y += 14
        form.control(control, x: form.x, width: min(control.width(zoom), form.width - 2), height: button)
        form.flow.y += button + 2
        close(form, at: form.flow.y)
    }

    /// A key or command to copy.
    private func secret(_ text: String, id: String, copy: String, _ form: inout FormLayout) {
        form.flow.y += 14
        let top = form.flow.y, box = form.flow.ink.boxes.count
        form.box(.zero, .border)
        form.box(.zero, .tint)
        var flow = Flow(zoom)
        flow.y = top + 10
        flow.line([Markdown.Span(text: text)], x: form.x + 12, width: form.width - 24, role: .mono, size: 14, leading: 21)
        form.flow.ink.texts += flow.ink.texts
        form.flow.y = flow.y + 10
        let rect = CGRect(x: form.x, y: top, width: form.width, height: form.flow.y - top)
        form.flow.ink.boxes[box].rect = rect
        form.flow.ink.boxes[box + 1].rect = rect.insetBy(dx: 1, dy: 1)
        taps.append(Tap(id: id + ".text", label: text, rect: rect, role: .staticText))
        control(id, copy, isSecondary: true, &form)
        form.flow.y += 14
    }

    // MARK: Page

    func step(dt: Float, viewportPt: CGSize, safeArea: UIEdgeInsets, now: CFTimeInterval) -> Bool {
        editor?.develop()
        // What arrives mid-scroll waits for the page to rest.
        if width != viewportPt.width || needsLayout && !scrollView.isDragging && !scrollView.isDecelerating {
            needsLayout = false
            width = viewportPt.width
            form = page.map { build($0, width) }
            let shown = form?.fields.map(\.field) ?? []
            for field in fields { field.isHidden = !shown.contains { $0 === field } }
        }
        let y = safeArea.top + self.top
        origin = y
        form?.place(y: y)
        editor?.place(y: y + editorTop)
        let size = CGSize(width: width, height: y + (form?.flow.y ?? 0) + (hasFailed ? 160 : 0) + safeArea.bottom)
        if scrollView.contentSize != size { scrollView.contentSize = size }
        return scrollView.isTracking || scrollView.isDecelerating
    }

    func buildScene(ctx: RenderContext, viewportPt: CGSize, safeArea: UIEdgeInsets, scale: Float, isLightMode: Bool, activeTouchPt: CGPoint?, pressedID: String?) {
        draw(ctx, viewportPt, top: safeArea.top - scrollView.contentOffset.y, isLightMode: isLightMode, pressedID: pressedID)
        let offset = scrollView.contentOffset.y, past = Float(min(1, max(0, (offset - self.top) / 30)))
        Masthead.edge(ctx, safeArea: safeArea, offset: offset, tint: Theme.night + (ctx.clearColor - Theme.night) * past)
    }

    func draw(_ ctx: RenderContext, _ viewportPt: CGSize, top: CGFloat, isLightMode: Bool, pressedID: String?) {
        let pen = Pen(ctx: ctx, theme: isLightMode ? .light : .dark, pressed: pressedID), width = viewportPt.width, y = top + self.top
        ctx.clearColor = pen.theme.paper
        if top > 0 { pen.fill(CGRect(x: 0, y: 0, width: width, height: top), Theme.night) }
        if y > -pen.margin { pen.toolbar(width: width, y: top, zoom: zoom, toolbar) }
        if hasFailed { pen.retry(width: width, y: y + (form?.flow.y ?? 0), zoom: zoom) }
        guard let form else { return }
        form.draw(pen, y: y)
        if let portrait, let avatar = page?.avatar {
            let key = "avatar\(avatar.hashValue)"
            if Sprites.avatars[key] == nil { Sprites.avatars[key] = avatar }
            pen.image(key, portrait.width, at: CGPoint(x: portrait.midX, y: y + portrait.midY))
        }
        for coin in coins { pen.image("coin", zoom.icon(16), at: CGPoint(x: coin.x, y: y + coin.y)) }
        for item in icons { pen.icon(item.icon, item.size, at: CGPoint(x: item.center.x, y: y + item.center.y), pen.theme.color(item.tone)) }
        if let table { table.table.draw(pen, y: y + table.top) }
        for tap in taps {
            pen.hit(tap.id, tap.rect.offsetBy(dx: 0, dy: y), role: tap.role, label: tap.label, value: tap.value, z: tap.role == .staticText ? 0 : 1, isInteractive: tap.role != .staticText, radius: tap.radius, isSelected: tap.isSelected)
        }
        for link in form.flow.ink.links { pen.hit("link.\(link.id)", link.rect.offsetBy(dx: 0, dy: y).insetBy(dx: -4, dy: -6), role: .link, label: link.label, z: 1, radius: 4) }
        if isEditing { editor?.draw(pen, y: y + editorTop) }
    }

    var toolbar: Toolbar { Toolbar(showsTabs: false) }
    var chromeHeight: CGFloat { self.top }

    private func url(_ id: String) -> URL? { table?.table.url(id) ?? form?.flow.ink.links.first { "link.\($0.id)" == id }?.url }

    func handleTap(id: String, pointPt: CGPoint) {
        if id.hasPrefix("art.") { editor?.tap(id) } else if let url = url(id) { go(url) } else { act(id) }
    }

    func menu(for id: String) -> Menu? {
        if let menu = editor?.menu(for: id) { return menu }
        guard let url = url(id) else { return nil }
        // The link to the bot carries a secret.
        return Menu(items: url.host() == "t.me" ? [.opener(id, url)] : [.opener(id, url), .copyLink(url), .share(url)])
    }
}
