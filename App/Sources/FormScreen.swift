import MZCore
import UIKit
import ZeroKitCore
import ZeroKitIOS

/// A post the member wants to change, and the discussion it is in.
struct Post {
    let id, story: Int
    /// Set for a story.
    var title: String?
    var community = ""
}

struct FormLayout {
    struct Link {
        let id, label: String
        let rect: CGRect
    }

    var flow: Flow
    let x, width: CGFloat
    private(set) var fields: [(field: any FormField, rect: CGRect)] = []
    private(set) var controls: [(control: Control, rect: CGRect)] = []
    private(set) var links: [Link] = []
    private(set) var labels: [(text: String, rect: CGRect, role: AXRole)] = []
    private(set) var notices: [CGRect] = []

    private var zoom: Zoom { flow.zoom }

    init(_ zoom: Zoom, x: CGFloat = 14, width: CGFloat) {
        flow = Flow(zoom)
        (self.x, self.width) = (x, width)
    }

    mutating func text(_ spans: [Markdown.Span], size: CGFloat = 16, leading: CGFloat = 24, tone: StoryRow.Tone = .ink, font: FontRole = .regular, role: AXRole = .staticText, inset: CGFloat = 0) {
        let top = flow.y
        flow.line(spans, x: x + inset, width: width - inset * 2, tone: tone, role: font, size: size, leading: leading)
        labels.append((spans.map(\.text).joined(), CGRect(x: x, y: top, width: width, height: flow.y - top), role))
    }

    mutating func text(_ text: String, size: CGFloat = 16, leading: CGFloat = 24, tone: StoryRow.Tone = .ink, font: FontRole = .regular, role: AXRole = .staticText) {
        self.text([Markdown.Span(text: text)], size: size, leading: leading, tone: tone, font: font, role: role)
    }

    mutating func piece(_ string: String, x: CGFloat, middle: CGFloat, _ role: FontRole, _ size: CGFloat, _ tone: StoryRow.Tone) {
        flow.ink.texts.append(StoryRow.Text(string: string, x: x, baseline: middle + size * 0.35, role: role, size: size, tone: tone))
    }

    @discardableResult mutating func link(_ id: String, _ string: String, x: CGFloat, middle: CGFloat, size: CGFloat, font: FontRole = .regular) -> CGFloat {
        let wide = Fonts.width(string, font, size)
        piece(string, x: x, middle: middle, font, size, .active)
        links.append(Link(id: id, label: string.trimmingCharacters(in: CharacterSet(charactersIn: " ↗↙▾")), rect: CGRect(x: x - 6, y: middle - max(17, size), width: wide + 12, height: max(34, size * 2))))
        return x + wide
    }

    mutating func field(_ field: any FormField, height: CGFloat) {
        field.style(zoom)
        fields.append((field, CGRect(x: x, y: flow.y, width: width, height: height.rounded())))
        flow.y += height.rounded()
    }

    mutating func control(_ control: Control, x: CGFloat, width: CGFloat, height: CGFloat) {
        controls.append((control, CGRect(x: x, y: flow.y, width: width, height: height)))
    }

    mutating func box(_ rect: CGRect, _ fill: Ink.Fill) { flow.ink.boxes.append(Ink.Box(rect: rect, fill: fill)) }

    /// The site's `.notice`: tinted, with a bar at its left.
    mutating func notice(_ text: String) {
        let top = flow.y
        flow.y += 12
        self.text([Markdown.Span(text: text)], inset: 14)
        flow.y += 12
        let rect = CGRect(x: x, y: top, width: width, height: flow.y - top)
        box(rect, .tint)
        notices.append(CGRect(x: x, y: top, width: 4, height: rect.height))
    }

    func draw(_ pen: Pen, y: CGFloat, isEnabled: Bool = true) {
        pen.ink(flow.ink, dy: y)
        for bar in notices { pen.fill(bar.offsetBy(dx: 0, dy: y), pen.theme.voted) }
        for (field, rect) in fields { field.draw(pen, rect.offsetBy(dx: 0, dy: y), isEnabled: isEnabled) }
        for (control, rect) in controls { control.draw(pen, rect.offsetBy(dx: 0, dy: y), zoom) }
        for link in links { pen.hit(link.id, link.rect.offsetBy(dx: 0, dy: y), role: .link, label: link.label, z: 3, radius: 4) }
        for (n, label) in labels.enumerated() { pen.hit("label.\(n)", label.rect.offsetBy(dx: 0, dy: y), role: label.role, label: label.text, isInteractive: false) }
    }

    /// Moves the fields over their boxes. The origin is in the scroll view's coordinates.
    func place(y: CGFloat) {
        for (field, rect) in fields where field.frame != rect.offsetBy(dx: 0, dy: y) { field.frame = rect.offsetBy(dx: 0, dy: y) }
    }
}

final class FormScreen: CanvasPage {
    enum Kind {
        case loading, failed
        case refused(String)
        case story(StoryForm)
        case comment(EditForm)
    }

    var act: (String) -> Void = { _ in }
    var kind = Kind.loading { didSet { needsLayout = true } }
    var zoom: Zoom { didSet { needsLayout = true } }
    var isBusy = false { didSet { needsLayout = true } }
    var error: String? { didSet { needsLayout = true } }
    var status = "" { didSet { needsLayout = true } }
    var preview: Preview? { didSet { needsLayout = true } }
    let title = TextArea(), text = TextArea()
    private let scrollView: UIScrollView
    private var layout: FormLayout?
    private var width: CGFloat = 0
    private var needsLayout = true
    private var balance: Int?

    init(zoom: Zoom, scrollView: UIScrollView) {
        self.zoom = zoom
        self.scrollView = scrollView
        title.isSingleLine = true
        title.returnKeyType = .next
        title.limit = 140
        title.accessibilityLabel = "Title"
        title.accessibilityIdentifier = "form.title"
        text.isScrollEnabled = true
        text.accessibilityIdentifier = "form.text"
        title.submitted = { [weak self] in _ = self?.text.becomeFirstResponder() }
    }

    func setNeedsLayout() { needsLayout = true }

    var fields: [TextArea] {
        switch kind {
        case .story: [title, text]
        case .comment: [text]
        default: []
        }
    }

    // MARK: Layout

    private func build(_ width: CGFloat) -> FormLayout {
        var page = FormLayout(zoom, width: width - 28)
        page.flow.y = 17
        switch kind {
        case .loading, .failed: break
        case .refused(let notice):
            page.notice(notice)
        case .story(let form):
            story(form, &page)
        case .comment(let form):
            comment(form, &page)
        }
        page.flow.y += 46
        return page
    }

    private func label(_ string: String, _ page: inout FormLayout) {
        page.piece(string, x: 14, middle: page.flow.y + zoom(21) / 2, .semibold, zoom(14), .ink)
        page.flow.y += zoom(21) + 5
    }

    private var single: CGFloat { zoom(16) * 1.45 + 20 }
    private var button: CGFloat { max(42, zoom(14) * 1.35 + 21) }

    private func story(_ form: StoryForm, _ page: inout FormLayout) {
        guard let duplicate = form.duplicate else { return }
        page.text("Starting another discussion splits the conversation. Only do this if the original title or accompanying text has serious problems.")
        page.flow.y += 17
        if let error {
            page.notice(error)
            page.flow.y += 14
        }
        label("Title", &page)
        page.field(title, height: single)
        page.flow.y += 14
        if !form.url.isEmpty {
            label("URL", &page)
            page.text(form.url, size: 13, leading: 19.5, tone: .muted)
            page.flow.y += 14
        }
        let line = zoom(21), mono = zoom(12), count = form.count, start = page.width - Fonts.width(count, .mono, mono)
        page.piece("Story text", x: 14, middle: page.flow.y + line / 2, .semibold, zoom(14), .ink)
        if start < Fonts.width("Story text", .semibold, zoom(14)) + 8 { page.flow.y += line }
        page.piece(count, x: 14 + start, middle: page.flow.y + line / 2, .mono, mono, .muted)
        page.flow.y += line + 5
        text.placeholder = Composer.hint
        page.field(text, height: zoom(16) * 1.55 * 4 + 20)
        page.flow.y += 8
        if !duplicate.text.isEmpty { page.text("Edits here and in the comment box are independent.", size: 13, leading: 19.5, tone: .muted) }
        page.flow.y += 14
        let box = zoom(16), top = page.flow.y
        page.flow.y += 2
        page.flow.line([Markdown.Span(text: "I’ve read the original and want to start a separate discussion.")], x: 14 + box + 8, width: page.width - box - 8, role: .semibold, size: 14, leading: 21)
        checkbox = CGRect(x: 14, y: top + 2 + (zoom(21) - box) / 2, width: box, height: box)
        checkRow = CGRect(x: 14, y: top - 4, width: page.width, height: page.flow.y - top + 8)
        page.flow.y += 14
        wait = form.lock.isOn ? (form.lock.room(page.width, zoom(14)), page.flow.y) : nil
        if let wait { page.flow.y += wait.room.height + 14 }
        let account: Account? = if case .member(let account) = Session.shared.state { account } else { nil }
        var control = Control(id: "form.post", title: duplicate.isAnonymous ? "Publish anonymously" : "Publish as " + (account?.name ?? ""), price: duplicate.price,
                              isEnabled: (account?.balance ?? 0) >= duplicate.price && isChecked && !isBusy && !form.quote.isOver && !form.lock.isOn)
        control.isSecondary = duplicate.isAnonymous
        control.isStacked = true
        page.control(control, x: 14, width: page.width - 2, height: button)
        page.flow.y += button + 10
    }

    var isChecked = false { didSet { needsLayout = true } }
    private var wait: (room: PostLock.Room, y: CGFloat)?
    private var checkbox = CGRect.zero, checkRow = CGRect.zero

    private func comment(_ form: EditForm, _ page: inout FormLayout) {
        let isChanged = text.content != form.text
        if let error {
            page.notice(error)
            page.flow.y += 14
        }
        label("Comment", &page)
        text.placeholder = Composer.hint
        page.field(text, height: zoom(16) * 10)
        page.flow.y += 14
        page.text(isChanged ? "Live preview" : "Saved", size: 14, leading: 21, font: .bold, role: .heading)
        page.flow.y += 5
        page.box(CGRect(x: 14, y: page.flow.y, width: page.width, height: 1), .border)
        page.flow.y += 11
        previewTop = page.flow.y
        page.flow.y += (preview?.height ?? zoom(24)) + 14
        func code(_ text: String) -> Markdown.Span { Markdown.Span(text: text, style: .code) }
        func plain(_ text: String) -> Markdown.Span { Markdown.Span(text: text) }
        let help: [[Markdown.Span]] = [
            Composer.inline,
            [plain("Bullets start with "), code("*"), plain(", "), code("-"), plain(" or "), code("+"), plain(" and a space. Indent by one to three spaces for a sublist.")],
            [code("[label](https://example.com)"), plain(" for a link")],
            [plain("Start a line with "), code(">"), plain(" to quote or four spaces for code. For a code block, put "), code("```"), plain(" on a line before and after the code.")],
            [plain("For highlighting, start with "), code("```python"), plain(" or use ")] + ["c", "cpp", "go", "js", "ts", "java", "rust", "sh", "sql"].flatMap { [code($0), plain($0 == "sql" ? " or " : ", ")] } + [code("json"), plain(".")],
        ]
        for line in help {
            page.text(line, size: 13, leading: 19.5, tone: .muted)
            page.flow.y += 6
        }
        page.flow.y += 8
        let save = Control(id: "form.save", title: isChanged ? "Save" : "Saved", isGray: true, isEnabled: isChanged && !isBusy), wide = max(save.width(zoom), zoom(14) * 3.1 + 30)
        page.control(save, x: 14, width: wide, height: button)
        let middle = page.flow.y + button / 2, end = page.link("form.cancel", "Back to thread", x: 14 + wide + 12, middle: middle, size: zoom(14))
        let status = isChanged ? "Unsaved changes" : status, size = zoom(12)
        if end + 12 + Fonts.width(status, .monoMedium, size) <= page.width + 14 {
            page.piece(status, x: end + 12, middle: middle, .monoMedium, size, .active)
            page.flow.y += button
        } else {
            page.flow.y += button + 8
            page.piece(status, x: 14, middle: page.flow.y + size, .monoMedium, size, .active)
            page.flow.y += size * 2
        }
        page.flow.y += 14
        page.text("Only Save publishes your changes. You can edit for 24 hours after posting.", size: 13, leading: 19.5, tone: .muted)
    }

    private var previewTop: CGFloat = 0

    // MARK: Page

    func step(dt: Float, viewportPt: CGSize, safeArea: UIEdgeInsets, now: CFTimeInterval) -> Bool {
        let balance: Int? = if case .member(let account) = Session.shared.state { account.balance } else { nil }
        if balance != self.balance {
            self.balance = balance
            needsLayout = true
        }
        if needsLayout || layout == nil || width != viewportPt.width {
            needsLayout = false
            width = viewportPt.width
            layout = build(width)
        }
        guard let layout else { return false }
        layout.place(y: safeArea.top)
        let size = CGSize(width: width, height: safeArea.top + layout.flow.y + safeArea.bottom)
        if scrollView.contentSize != size { scrollView.contentSize = size }
        return scrollView.isTracking || scrollView.isDecelerating
    }

    func buildScene(ctx: RenderContext, viewportPt: CGSize, safeArea: UIEdgeInsets, scale: Float, isLightMode: Bool, activeTouchPt: CGPoint?, pressedID: String?) {
        draw(ctx, viewportPt, top: safeArea.top - scrollView.contentOffset.y, isLightMode: isLightMode, pressedID: pressedID)
    }

    func draw(_ ctx: RenderContext, _ viewportPt: CGSize, top: CGFloat, isLightMode: Bool, pressedID: String?) {
        let pen = Pen(ctx: ctx, theme: isLightMode ? .light : .dark, pressed: pressedID), theme = pen.theme, width = viewportPt.width
        ctx.clearColor = theme.paper
        let y = top
        if case .failed = kind {
            let message = "Tap to retry", w = ctx.atlas.measureWidth(text: message, role: .monoMedium, sizePt: zoom.bar(15))
            pen.text(message, x: (width - w) / 2, middle: y + 80, .monoMedium, zoom.bar(15), theme.muted)
            pen.hit("retry", CGRect(x: 0, y: y, width: width, height: 160), label: "Could not load. Retry")
        }
        guard let layout else { return }
        layout.draw(pen, y: y, isEnabled: !isBusy)
        if case .story(let form) = kind {
            if let wait { form.lock.draw(pen, "form.wait", x: 14, y: y + wait.y, width: width - 28, wait.room) }
            let box = checkbox.offsetBy(dx: 0, dy: y)
            pen.fill(box, isChecked ? theme.active : theme.border)
            if !isChecked { pen.fill(box.insetBy(dx: 1, dy: 1), theme.paper) }
            if isChecked { pen.centered("✓", x: box.midX, middle: box.midY, zoom(12), theme.paper) }
            pen.hit("form.check", checkRow.offsetBy(dx: 0, dy: y), label: "I’ve read the original and want to start a separate discussion.", value: isChecked ? "checked" : "unchecked", z: 2, radius: 4)
        }
        guard let preview, case .comment = kind else { return }
        pen.ink(preview.ink, dy: y + previewTop)
        pen.hit("preview", CGRect(x: 14, y: y + previewTop, width: width - 28, height: preview.height), role: .staticText, label: preview.ink.plain, isInteractive: false)
    }

    var toolbar: Toolbar { Toolbar(showsTabs: false) }

    func handleTap(id: String, pointPt: CGPoint) {
        switch id {
        case "form.check": isChecked.toggle()
        default: act(id)
        }
    }

    func menu(for id: String) -> Menu? { nil }
}

final class FormViewController: CanvasViewController {
    enum Purpose {
        case edit(Post)
        case separate(Duplicate, String)
    }

    private let purpose: Purpose
    /// The page under the sheet.
    private weak var origin: CanvasViewController?
    override var refreshes: Bool { false }
    private lazy var screen = FormScreen(zoom: Zoom(traitCollection), scrollView: scrollView)
    private var form: StoryForm?
    private var loading: Task<Void, Never>?
    private var previewing: Task<Void, Never>?

    init(_ purpose: Purpose, over origin: CanvasViewController) {
        self.purpose = purpose
        self.origin = origin
        super.init(nibName: nil, bundle: nil)
        title = switch purpose {
        case .edit(let post): post.title == nil ? "Edit comment" : "Edit story"
        case .separate: "Publish separately"
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    static func sheet(_ purpose: Purpose, over origin: CanvasViewController) -> Sheet {
        let heading = switch purpose {
        case .edit(let post): post.title == nil ? ("Edit comment", "") : ("Editing in", Site.scope(post.community))
        case .separate: ("Publish separately", "")
        }
        return Sheet(FormViewController(purpose, over: origin), heading: heading)
    }

    isolated deinit {
        loading?.cancel()
        previewing?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        page = screen
        screen.act = { [weak self] in self?.act($0) }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: FormViewController, _) in
            self.screen.zoom = Zoom(self.traitCollection)
            self.preview()
            self.canvas.requestRender()
        }
        switch purpose {
        case .separate(let duplicate, let community): show(StoryForm(community: community, duplicate: duplicate))
        case .edit: load()
        }
    }

    override func keyboardChanged(_ duration: TimeInterval, _ options: UIView.AnimationOptions) { (navigationController as? Sheet)?.covered = covered }

    private func close() { (navigationController as? Sheet)?.close() }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        preview()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        form?.hold()
        if case .comment(let edit) = screen.kind { Self.held[[edit.id, edit.version]] = screen.text.content == edit.text ? nil : screen.text.content }
    }

    override func viewerChanged() {
        form = nil
    }

    private func load() {
        screen.kind = .loading
        loading = Task { [weak self] in
            do {
                guard case .edit(let post) = self?.purpose else { return }
                let edit = try await MZClient().editForm(post.id)
                guard let self, !Task.isCancelled else { return }
                if edit.isStory {
                    navigationController?.setViewControllers([WriterViewController(StoryForm(community: post.community, editing: edit), over: origin)], animated: false)
                } else { show(edit) }
            } catch {
                guard let self, !Task.isCancelled else { return }
                if case ClientError.refused(let notice) = error { screen.kind = .refused(notice) } else { screen.kind = .failed }
                askRules(error)
            }
            self?.canvas.requestRender()
        }
    }

    private func show(_ form: StoryForm) {
        self.form = form
        screen.text.leading = 1.55
        screen.text.accessibilityLabel = "Text"
        screen.kind = .story(form)
        screen.title.content = form.title
        screen.text.content = form.text
        for field in screen.fields {
            host(field)
            field.edited = { [weak self, weak form] in
                guard let self, let form else { return }
                form.title = screen.title.content
                form.text = screen.text.content
                screen.error = nil
            }
        }
        form.changed = { [weak self] in
            self?.screen.setNeedsLayout()
            self?.canvas.requestRender()
        }
        form.ticked = { [weak self] in self?.canvas.requestRender() }
    }

    /// Unsaved comment edits by comment and version, so a stray swipe back loses nothing.
    private static var held: [[Int]: String] = [:]
    static func forget() { held = [:] }

    private func show(_ edit: EditForm) {
        screen.text.isMono = true
        screen.text.limit = Composer.limit
        screen.text.accessibilityLabel = "Comment"
        screen.text.content = Self.held[[edit.id, edit.version]] ?? edit.text
        screen.kind = .comment(edit)
        host(screen.text)
        screen.text.edited = { [weak self] in
            guard let self else { return }
            screen.status = ""
            screen.error = nil
            preview()
            canvas.requestRender()
        }
        preview()
    }

    private func preview() {
        guard view.bounds.width > 0 else { return }
        guard case .comment = screen.kind else { return }
        let markdown = screen.text.content, zoom = Zoom(traitCollection), width = view.bounds.width - 28
        previewing?.cancel()
        previewing = Task { [weak self] in
            let preview = await Preview.make(markdown, story: false, x: 14, width: width, zoom: zoom)
            guard !Task.isCancelled else { return }
            self?.screen.preview = preview
            self?.canvas.requestRender()
        }
    }

    override var typing: (field: any FormField, bottom: CGFloat)? { screen.fields.first(where: \.isFirstResponder).map { ($0, $0.frame.maxY + 8) } }

    // MARK: Actions

    private func act(_ id: String) {
        switch id {
        case "retry": load()
        case "form.cancel": close()
        case "form.save": saveComment()
        case "form.post": form?.duplicate?.isAnonymous == true ? publish(.anonymous) : publish(.post)
        default: view.endEditing(true)
        }
    }

    private func publish(_ action: StoryForm.Action) {
        guard let form, !form.isBusy else { return }
        guard !form.lock.isOn else { return Haptics.fail(view) }
        guard case .member = Session.shared.state else { return logIn() }
        if let problem = form.problem() {
            Haptics.fail(view)
            let (message, field) = switch problem {
            case .title(let message): (message, screen.title)
            case .url(let message), .text(let message): (message, screen.text)
            }
            toast?.show(message)
            field.becomeFirstResponder()
            return
        }
        view.endEditing(true)
        let send = { [weak self] in
            guard let self else { return }
            screen.error = nil
            self.send(form, action, busy: { [weak self] in self?.setBusy($0) }, failed: { [weak self] in self?.show(error: $0) }, done: { [weak self] in
                guard let self else { return }
                finish($0, over: origin)
            })
        }
        action == .anonymous ? confirmAnonymous(send) : send()
    }

    private func setBusy(_ busy: Bool) {
        screen.isBusy = busy
        for field in screen.fields { field.isEditable = !busy }
        canvas.requestRender()
    }

    private func show(error: String) {
        screen.error = error
        canvas.renderNow()
        scrollView.setContentOffset(.zero, animated: true)
        UIAccessibility.post(notification: .announcement, argument: error)
    }

    private func saveComment() {
        guard case .comment(let edit) = screen.kind, case .edit(let post) = purpose, !screen.isBusy, case .member(let account) = Session.shared.state else { return }
        guard !screen.text.isBlank else {
            Haptics.fail(view)
            _ = screen.text.becomeFirstResponder()
            return
        }
        view.endEditing(true)
        let text = screen.text.content
        setBusy(true)
        Task { [weak self] in
            do {
                let version = try await MZClient().edit(edit.id, version: edit.version, text: text, csrf: account.csrf)
                guard let self else { return }
                var saved = edit
                (saved.version, saved.text) = (version, text)
                Haptics.confirm(view)
                screen.kind = .comment(saved)
                screen.status = "Saved"
                announce(story: post.story)
                UIAccessibility.post(notification: .announcement, argument: "Saved")
            } catch ClientError.refused(let notice) {
                self?.show(error: notice)
            } catch {
                self?.fail(error, unsure: "Could not confirm the save. Check the comment before trying again.")
            }
            self?.setBusy(false)
        }
    }
}

extension CanvasViewController {
    func delete(_ post: Post) {
        let isStory = post.title != nil
        Dialog.show(in: view.window ?? view, title: isStory ? "Delete story?" : "Delete comment?", paragraphs: isStory ? [
            [Markdown.Span(text: post.title ?? "", style: .bold)],
            [Markdown.Span(text: "You can delete a story during its first 7 days and only before its first comment. This can’t be undone.")],
        ] : [
            [Markdown.Span(text: "Your name and comment will disappear. If there are replies, the posting time and score will stay visible under "),
             Markdown.Span(text: "deleted comment", style: .bold), Markdown.Span(text: ". This can’t be undone.")],
        ], actions: [Dialog.Action(title: "Cancel"), Dialog.Action(title: "Delete") { [weak self] in
            self?.change(post, done: isStory ? "Story deleted" : "Comment deleted", leaves: isStory) { try await MZClient().delete(post.id, version: MZClient().deleteVersion(post.id), csrf: $0) }
        }])
    }

    func anonymize(_ post: Post) {
        let isStory = post.title != nil
        Dialog.show(in: navigationController?.view ?? view, title: "Remove your name?", paragraphs: (post.title.map { [[Markdown.Span(text: $0, style: .bold)]] } ?? []) + [
            [Markdown.Span(text: "This is permanent and free.", style: .bold),
             Markdown.Span(text: " A random name will replace yours. " + (isStory ? "The story, its score and the entire discussion will stay public." : "The text, date, score, reactions and replies will stay public."))],
            [Markdown.Span(text: "The \(isStory ? "story" : "comment") leaves your profile and your replies inbox. You’ll lose author controls, reply alerts and future streetcred rewards for it. Past charges and rewards stay the same.")],
            [Markdown.Span(text: "The text or someone else’s reply could still identify you. "), Markdown.Span(text: "Request removal of personal information", link: Site.privacy("contact")), Markdown.Span(text: " at any time.")],
        ], actions: [Dialog.Action(title: "Cancel"), Dialog.Action(title: "Remove my name") { [weak self] in
            self?.change(post, done: "Your name was removed") { try await MZClient().anonymize(post.id, version: MZClient().anonymizeVersion(post.id), csrf: $0) }
        }], open: { [weak self] in
            self?.browse($0)
            return true
        })
    }

    /// Sends a change that takes the post, or the author's name on it, away.
    private func change(_ post: Post, done: String, leaves: Bool = false, _ send: @escaping (String) async throws -> Void) {
        guard case .member(let account) = Session.shared.state else { return }
        // The page may close before the site answers.
        let toast = toast
        Task { [weak self] in
            do {
                try await send(account.csrf)
                Self.announce(story: post.story, isStory: post.title != nil, from: self)
                toast?.show(done)
                guard let self else { return }
                Haptics.confirm(view)
                if let navigationController, leaves, (self as? ThreadViewController)?.storyID == post.id {
                    let stack = navigationController.viewControllers.filter { ($0 as? ThreadViewController)?.storyID != post.id }
                    navigationController.setViewControllers(stack, animated: true)
                } else {
                    _ = await refresh()
                    canvas.requestRender()
                }
            } catch { Self.fail(error, unsure: "Connection interrupted. Reload to check before trying again.", on: toast, from: self) }
        }
    }

    func send(_ form: StoryForm, _ action: StoryForm.Action, busy: @escaping (Bool) -> Void, failed: @escaping (String) -> Void, done: @escaping (MZClient.Published?) -> Void) {
        guard !form.isBusy, action == .find || !form.lock.isOn, case .member(let account) = Session.shared.state else { return }
        form.isBusy = true
        busy(true)
        let epoch = Session.shared.epoch
        Task { [weak self] in
            do {
                let result = try await form.send(action, csrf: account.csrf)
                guard epoch == Session.shared.epoch else {
                    form.isBusy = false
                    return busy(false)
                }
                // An existing link opens its discussion without publishing the text, so the draft stays.
                if case .existing = result {} else {
                    form.published()
                    self.map { Haptics.confirm($0.view) }
                    if case .story = result { await Session.shared.refresh() }
                }
                form.isBusy = false
                done(result)
            } catch {
                form.isBusy = false
                busy(false)
                guard epoch == Session.shared.epoch else { return }
                self.map { Haptics.fail($0.view) }
                if case ClientError.wait(let seconds) = error { return form.lock.start(seconds) }
                if case ClientError.refused(let notice) = error { return failed(notice) }
                failed(form.editing == nil ? "Could not confirm publication. Check New before trying again." : "Could not confirm the save. Check the story before trying again.")
            }
        }
    }

    /// Closes the sheet, still locked, over the page a published story now belongs to.
    func finish(_ result: MZClient.Published?, editing id: Int? = nil, over origin: CanvasViewController?) {
        switch result {
        case nil:
            if let id { announce(story: id, isStory: true) }
            (navigationController as? Sheet)?.close()
        case .story(let id):
            announce(story: id, isStory: true)
            Task { await land(id, over: origin) }
        case .existing(let id): Task { await land(id, over: origin) }
        }
    }

    private func land(_ id: Int, over origin: CanvasViewController?) async {
        let header = try? await Self.header(id)
        defer { (navigationController as? Sheet)?.close() }
        guard let navigation = origin?.navigationController as? Navigation else { return }
        guard let header, let story = header.story else { return navigation.toast.show("Could not open the discussion. Check New.") }
        // An older page of the same discussion gives way to the fresh one.
        navigation.setViewControllers(navigation.viewControllers.filter { ($0 as? ThreadViewController)?.storyID != id } + [ThreadViewController(story: story, duplicate: header.duplicate)], animated: false)
    }

    func confirm(_ question: String, _ title: String, _ run: @escaping () -> Void) {
        Dialog.show(in: view.window ?? view, title: question, paragraphs: [], actions: [Dialog.Action(title: "Cancel"), Dialog.Action(title: title) { [weak self] in
            run()
            self?.canvas.requestRender()
        }])
    }

    func shareMarkdown(_ file: URL?) {
        guard let file else { return }
        share(file, from: "draft.options")
    }

    func draftOptions(_ form: StoryForm, discarded: @escaping () -> Void) {
        let editing = form.editing != nil, spans = { (text: String) in [Markdown.Span(text: text)] }
        Dialog.show(in: view.window ?? view, title: editing ? "Draft of this story" : "Draft in " + Site.scope(form.community), paragraphs: [
            spans(editing ? "Edits are saved separately for this story. You can reopen the editor for 24 hours after posting. Logging out removes drafts on this device."
                : "This device can keep one new draft per community for 30 days. Logging out removes drafts on this device."),
            spans("Turning off autosave removes this copy and keeps the editor open. Download a copy before leaving."),
        ], actions: [
            Dialog.Action(title: "Close"),
            Dialog.Action(title: "Download Markdown") { [weak self] in self?.shareMarkdown(StoryForm.markdown(form.title, form.url, form.text)) },
            Dialog.Action(title: form.autosaves ? "Disable autosave" : "Enable autosave") { [weak self] in
                if form.autosaves { return form.stopSaving() }
                form.replacesAnother ? self?.confirm("Use this version and replace the saved draft?", "Replace") { form.resumeSaving() } : form.resumeSaving()
            },
            Dialog.Action(title: editing ? "Discard changes" : "Discard draft") { [weak self] in
                self?.confirm(editing ? "Discard these changes and restore the original story?" : "Discard this draft and clear the form?", "Discard") {
                    form.discard()
                    discarded()
                }
            },
        ])
    }
}
