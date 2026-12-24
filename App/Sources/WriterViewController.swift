import MZCore
import UIKit
import ZeroKitCore
import ZeroKitIOS

/// The one story editor, like the site's expanded one: the fields, a live preview and the ways to post.
final class WriterScreen: CanvasPage {
    enum Mode { case write, preview }

    let form: StoryForm
    let title = TextArea(), url = TextArea(), text = TextArea()
    var act: (String) -> Void = { _ in }
    /// How much of the page the keyboard covers, now and once it has settled.
    var rise: () -> (now: CGFloat, end: CGFloat) = { (0, 0) }
    var error: String? { didSet { isStale = true } }
    var isBusy = false { didSet { isStale = true } }
    var zoom: Zoom {
        didSet {
            heading = nil
            isStale = true
        }
    }
    private(set) var mode = Mode.write { didSet { isStale = true } }
    /// The bars around the text have to be laid out again.
    var isStale = true
    private var laid: (viewport: CGSize, safeArea: UIEdgeInsets, balance: Int?)?
    var preview: Preview? { didSet { prepared = 0 } }
    private let scrollView: UIScrollView
    private var top = FormLayout(Zoom(.current), width: 0), bottom = FormLayout(Zoom(.current), width: 0)
    private var heading: (title: String, url: String, width: CGFloat, layout: FormLayout)?
    private var area = CGRect.zero
    private var bottomY: CGFloat = 0
    private var prepared = 0

    init(_ form: StoryForm, zoom: Zoom, scrollView: UIScrollView) {
        self.form = form
        self.zoom = zoom
        self.scrollView = scrollView
        for field in [title, url] { field.isSingleLine = true }
        title.limit = 140
        title.returnKeyType = .next
        title.placeholder = "Title"
        title.accessibilityLabel = "Title"
        title.accessibilityIdentifier = "writer.title"
        title.submitted = { [weak self] in
            guard let self else { return }
            _ = (form.editing == nil ? url : text).becomeFirstResponder()
        }
        url.limit = 2048
        url.keyboardType = .URL
        url.returnKeyType = .next
        url.autocapitalizationType = .none
        url.autocorrectionType = .no
        url.placeholder = "URL, optional for text posts"
        url.accessibilityLabel = "URL, optional for text posts"
        url.accessibilityIdentifier = "writer.url"
        url.submitted = { [weak self] in _ = self?.text.becomeFirstResponder() }
        text.isMono = true
        text.isScrollEnabled = true
        text.leading = 1.55
        text.placeholder = form.editing == nil ? Composer.hint : ""
        text.accessibilityLabel = "Text"
        text.accessibilityIdentifier = "writer.text"
        fill()
    }

    var fields: [TextArea] { form.editing == nil ? [title, url, text] : [title, text] }

    /// Takes the fields from the form.
    func fill() {
        title.text = form.title
        url.text = form.url
        text.text = form.text
        isStale = true
    }

    /// How far into the text the editor is, for the preview to open at the same place.
    private var progress: CGFloat {
        let range = text.contentSize.height - text.bounds.height
        return range <= 0 ? 0 : min(1, max(0, text.contentOffset.y / range))
    }

    private var pending: CGFloat?

    func show(_ mode: Mode) {
        pending = self.mode == .write && mode == .preview ? progress : 0
        self.mode = mode
        for field in fields { field.isHidden = mode != .write }
    }

    // MARK: Layout

    private func layoutTop(_ width: CGFloat, safeTop: CGFloat) -> FormLayout {
        var page = FormLayout(zoom, width: width - 28)
        page.flow.y = safeTop + 12
        if mode == .write {
            page.field(title, height: zoom(16) * 1.45 + 20)
            page.flow.y += 10
            if form.editing == nil {
                page.field(url, height: zoom(16) * 1.45 + 20)
                page.flow.y += 10
            } else if !form.url.isEmpty {
                page.piece(Fonts.fit(form.url, .regular, zoom(13), in: page.width), x: 14, middle: page.flow.y + zoom(10), .regular, zoom(13), .muted)
                page.flow.y += zoom(20) + 10
            }
        }
        reach = page.flow.y - safeTop - 4
        let height = max(32, zoom(15) * 1.5 + 4), middle = page.flow.y + height / 2, strong = zoom.bar(15), size = zoom.bar(14)
        var x: CGFloat = 14
        func current(_ string: String) {
            let wide = Fonts.width(string, .bold, strong)
            page.piece(string, x: x, middle: middle, .bold, strong, .ink)
            underline = CGRect(x: x, y: middle + strong * 0.75, width: wide, height: 2)
            x += wide + 12
        }
        if mode == .write {
            current("Write")
            x = page.link("writer.preview", "Preview", x: x, middle: middle, size: size) + 12
            let count = form.count, mono = zoom.bar(11), wide = Fonts.width(count, .mono, mono)
            let formatting = Fonts.width("Formatting", .regular, size), fits = x + formatting + 12 + wide <= width - 14
            page.link("writer.formatting", "Formatting", x: fits ? width - 14 - wide - 12 - formatting : x, middle: middle, size: size)
            page.piece(count, x: width - 14 - wide, middle: fits ? middle : page.flow.y + height + mono / 2, .mono, mono, form.quote.isOver ? .voted : .muted)
            if !fits { page.flow.y += mono * 1.5 }
        } else {
            x = page.link("writer.write", "Write", x: x, middle: middle, size: size) + 12
            current("Live preview")
        }
        page.flow.y += height + (mode == .write ? 5 : 8)
        return page
    }

    private var underline = CGRect.zero
    /// How far the page scrolls to tuck the title and link away, which the text box gains.
    private(set) var reach: CGFloat = 0
    /// The bar at the bottom stays put. Only huge text with the keyboard up leaves no room for that.
    private(set) var isPinned = true
    var wantsRoom: Bool {
        let (now, end) = rise()
        return mode == .write && isPinned && text.isFirstResponder && scrollView.contentOffset.y < reach && text.contentSize.height > text.bounds.height - (end - now)
    }

    private func layoutBottom(_ width: CGFloat) -> FormLayout {
        var page = FormLayout(zoom, width: width - 28)
        let quote = form.quote
        if quote.isWarning {
            page.text(quote.hint, size: 13, leading: 13 * 1.35, tone: .voted, font: .semibold)
            page.flow.y += 10
        }
        if let error {
            page.notice(error)
            page.flow.y += 10
        }
        wait = form.lock.isOn ? (form.lock.room(page.width, zoom(14)), page.flow.y) : nil
        if let wait { page.flow.y += wait.room.height + 10 }
        let start = page.flow.y
        page.flow.y += 11
        let line = zoom(21), size = zoom.bar(13), options = "Draft options ▾", wide = Fonts.width(options, .regular, size), small = zoom.bar(12)
        let status = Fonts.fit(form.status, .regular, small, in: page.width - wide - 28)
        var x: CGFloat = 14
        if form.isSaved {
            check = CGPoint(x: x, y: page.flow.y + line / 2)
            x += Fonts.width("✓ ", .bold, small)
        } else { check = nil }
        page.piece(status, x: x, middle: page.flow.y + line / 2, .regular, small, .muted)
        page.link("draft.options", options, x: width - 14 - wide, middle: page.flow.y + line / 2, size: size)
        page.flow.y += line + 10
        var controls: [Control] = []
        if form.editing != nil {
            controls.append(Control(id: "writer.post", title: "Save changes", price: quote.charge > 0 ? quote.charge : nil, isExtension: quote.charge > 0, isEnabled: quote.canPost && canPost))
        } else {
            if quote.findsLink { controls.append(Control(id: "writer.find", title: "Find discussion", isEnabled: !isBusy)) }
            if quote.showsPost { controls.append(Control(id: "writer.post", title: "Post", price: quote.charge, isEnabled: quote.canPost && canPost)) }
            controls.append(Control(id: "writer.anonymous", title: "Post anonymously", price: 12, isSecondary: true, isEnabled: quote.canPostAnonymously && canPost))
        }
        let tall = max(44, zoom(14) * 1.35 + 21), widths = controls.map { $0.width(zoom) }, spare = page.width - 2 - widths.reduce(0, +) - 10 * CGFloat(widths.count - 1)
        x = 14
        for (n, control) in controls.enumerated() {
            let wide = spare < 0 ? page.width - 2 : widths[n] + (n == 0 ? spare : 0)
            page.control(control, x: x, width: wide, height: tall)
            if spare < 0 { page.flow.y += tall + 10 } else { x += wide + 10 }
        }
        page.flow.y += spare < 0 ? 5 : tall + 15
        tint = CGRect(x: 0, y: start, width: width, height: page.flow.y - start)
        return page
    }

    private var canPost: Bool { !isBusy && !form.lock.isOn }
    private var check: CGPoint?
    private var wait: (room: PostLock.Room, y: CGFloat)?
    private var tint = CGRect.zero

    private func layoutHeading(_ width: CGFloat) -> FormLayout {
        if let heading, heading.title == form.title, heading.url == form.url, heading.width == width { return heading.layout }
        var page = FormLayout(zoom, width: width - 28)
        page.flow.y = 12
        let title = form.title.trimmingCharacters(in: .whitespacesAndNewlines), url = form.url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty {
            page.text(title, size: 22, leading: 22 * 1.3, font: .bold, role: .heading)
            page.flow.y += 10
        }
        if !url.isEmpty {
            page.text(url, size: 13, leading: 19.5, tone: .muted)
            page.flow.y += 12
        }
        heading = (form.title, form.url, width, page)
        return page
    }

    // MARK: Page

    func step(dt: Float, viewportPt: CGSize, safeArea: UIEdgeInsets, now: CFTimeInterval) -> Bool {
        let width = viewportPt.width, (now, end) = rise(), visible = viewportPt.height - max(now, safeArea.bottom)
        let balance: Int? = if case .member(let account) = Session.shared.state { account.balance } else { nil }
        if isStale || laid?.viewport != viewportPt || laid?.safeArea != safeArea || laid?.balance != balance {
            (isStale, laid) = (false, (viewportPt, safeArea, balance))
            top = layoutTop(width, safeTop: safeArea.top)
            bottom = layoutBottom(width)
        }
        var size = CGSize(width: width, height: visible)
        if mode == .write {
            let least = zoom(16) * 1.55 * 3 + 20, room = visible - top.flow.y - 10 - bottom.flow.y
            isPinned = room + reach >= least
            let height = isPinned ? max(0, room + max(0, scrollView.contentOffset.y)) : max(least, room).rounded()
            text.style(zoom)
            area = CGRect(x: 14, y: top.flow.y, width: width - 28, height: height)
            UIView.performWithoutAnimation {
                if text.frame != area { text.frame = area }
                top.place(y: 0)
            }
            bottomY = isPinned ? visible - bottom.flow.y : area.maxY + 10
            size.height = isPinned ? viewportPt.height + reach : bottomY + bottom.flow.y + viewportPt.height - visible
        } else {
            let head = layoutHeading(width)
            bottomY = visible - bottom.flow.y
            size.height = max(visible, top.flow.y + head.flow.y + (preview?.height ?? 0) + 20 + bottom.flow.y) + viewportPt.height - visible
        }
        if scrollView.contentSize != size { scrollView.contentSize = size }
        if scrollView.verticalScrollIndicatorInsets.bottom != bottom.flow.y { scrollView.verticalScrollIndicatorInsets = UIEdgeInsets(top: top.flow.y, left: 0, bottom: bottom.flow.y, right: 0) }
        if let pending, mode != .preview || preview != nil {
            scrollView.contentOffset.y = pending * max(0, size.height - viewportPt.height)
            self.pending = nil
        }
        return prepare() || abs(now - end) > 0.1 || scrollView.isTracking || scrollView.isDecelerating
    }

    /// Shapes a little of a long preview each frame, ahead of the scroll.
    private func prepare() -> Bool {
        guard mode != .write, let texts = preview?.ink.texts, prepared < texts.count, let atlas else { return false }
        let deadline = CACurrentMediaTime() + 0.0015
        while prepared < texts.count, CACurrentMediaTime() < deadline {
            _ = atlas.shapeLine(text: texts[prepared].string, role: texts[prepared].role, sizePt: texts[prepared].size, scale: scale)
            prepared += 1
        }
        return prepared < texts.count
    }

    var atlas: GlyphAtlas?
    var scale: Float = 3

    func buildScene(ctx: RenderContext, viewportPt: CGSize, safeArea: UIEdgeInsets, scale: Float, isLightMode: Bool, activeTouchPt: CGPoint?, pressedID: String?) {
        draw(ctx, viewportPt, top: safeArea.top - scrollView.contentOffset.y, isLightMode: isLightMode, pressedID: pressedID)
    }

    func draw(_ ctx: RenderContext, _ viewportPt: CGSize, top: CGFloat, isLightMode: Bool, pressedID: String?) {
        let pen = Pen(ctx: ctx, theme: isLightMode ? .light : .dark, pressed: pressedID), theme = pen.theme, width = viewportPt.width, offset = scrollView.contentOffset.y
        ctx.clearColor = theme.paper
        let y = mode == .write ? -offset : 0
        if mode != .write {
            let start = self.top.flow.y - offset, head = layoutHeading(width)
            var pen = pen
            pen.clip = CGRect(x: 0, y: self.top.flow.y, width: width, height: max(0, bottomY - self.top.flow.y))
            head.draw(pen, y: start)
            if let preview {
                pen.ink(preview.ink, dy: start + head.flow.y)
                for link in preview.ink.links { pen.hit("url.\(link.url.absoluteString)", link.rect.offsetBy(dx: 0, dy: start + head.flow.y), role: .link, label: link.label, z: 1, radius: 4) }
                pen.hit("preview", CGRect(x: 14, y: start + head.flow.y, width: width - 28, height: preview.height), role: .staticText, label: preview.ink.plain, isInteractive: false)
            }
            pen.fill(CGRect(x: 0, y: 0, width: width, height: self.top.flow.y), theme.paper)
            if mode == .preview { pen.fill(CGRect(x: 14, y: self.top.flow.y - 1, width: width - 28, height: 1), theme.border) }
            pen.hit("cover.top", CGRect(x: 0, y: 0, width: width, height: self.top.flow.y), z: 2, highlights: false)
        }
        self.top.draw(pen, y: y, isEnabled: !isBusy)
        pen.fill(underline.offsetBy(dx: 0, dy: y), theme.ink)
        if mode == .write { text.draw(pen, area.offsetBy(dx: 0, dy: y), isEnabled: !isBusy) }

        let low = isPinned ? bottomY : bottomY + y
        pen.fill(CGRect(x: 0, y: low, width: width, height: viewportPt.height - low), theme.paper)
        pen.fill(CGRect(x: 0, y: low + tint.minY, width: width, height: max(tint.height, viewportPt.height - low - tint.minY)), theme.tint)
        pen.fill(CGRect(x: 0, y: low + tint.minY, width: width, height: 1), theme.border)
        if mode != .write { pen.hit("cover.bottom", CGRect(x: 0, y: low, width: width, height: viewportPt.height - low), z: 2, highlights: false) }
        bottom.draw(pen, y: low)
        if let wait { form.lock.draw(pen, "writer.wait", x: 14, y: low + wait.y, width: width - 28, wait.room) }
        if let check {
            pen.text("✓", x: check.x, middle: check.y + low, .bold, zoom.bar(12), isLightMode ? Color(0x178062) : Color(0x81d6b7))
        }
    }

    var toolbar: Toolbar { Toolbar(showsTabs: false) }
    func handleTap(id: String, pointPt: CGPoint) { act(id) }
    func menu(for id: String) -> Menu? { nil }
}

final class WriterViewController: CanvasViewController {
    private let form: StoryForm
    private lazy var screen = WriterScreen(form, zoom: Zoom(traitCollection), scrollView: scrollView)
    private var previewing: Task<Void, Never>?
    /// The page under the sheet.
    private weak var origin: CanvasViewController?

    init(_ form: StoryForm, over origin: CanvasViewController?) {
        self.form = form
        self.origin = origin
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    isolated deinit { previewing?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        page = screen
        screen.atlas = canvas.renderContext.atlas
        screen.scale = Float(traitCollection.displayScale)
        screen.act = { [weak self] in self?.act($0) }
        for field in screen.fields {
            host(field)
            field.edited = { [weak self] in self?.edited() }
        }
        scrollView.keyboardDismissMode = .none
        follower.isHidden = true
        view.addSubview(follower)
        screen.rise = { [weak self] in self.map { ($0.follower.layer.presentation()?.position.y ?? $0.covered, $0.covered) } ?? (0, 0) }
        form.changed = { [weak self] in
            self?.screen.isStale = true
            self?.canvas.requestRender()
        }
        form.ticked = { [weak self] in self?.canvas.requestRender() }
        start()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: WriterViewController, _) in
            self.screen.zoom = Zoom(self.traitCollection)
            self.preview()
            self.canvas.requestRender()
        }
    }

    /// Picks up the saved draft, unless the published story has changed since.
    private func start() {
        let draft = form.offer, isStale = draft.map(form.isStale) ?? false
        form.start(form.isUntouched && !isStale ? draft : nil)
        screen.fill()
        guard isStale, let draft else { return }
        Task { [weak self] in
            guard let self else { return }
            Dialog.show(in: view.window ?? view, title: "The published story has changed since your draft.", paragraphs: [], actions: [
                Dialog.Action(title: "Close"),
                Dialog.Action(title: "Download draft") { [weak self] in self?.shareMarkdown(StoryForm.markdown(draft.title, draft.url, draft.text)) },
            ])
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if form.isUntouched, form.editing == nil { focus() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if !isOut { form.hold() }
    }

    private var isOut = false
    override func viewerChanged() { isOut = true }

    private func focus() { _ = (form.title.isEmpty ? screen.title : screen.text).becomeFirstResponder() }

    private func edited() {
        form.title = screen.title.content
        if form.editing == nil { form.url = screen.url.content }
        form.text = screen.text.content
        screen.error = nil
        canvas.requestRender()
    }

    override var typing: (field: any FormField, bottom: CGFloat)? { screen.fields.first(where: \.isFirstResponder).map { ($0, $0.frame.maxY) } }

    override func revealCaret(animated: Bool = false) {
        if screen.wantsRoom, !scrollView.isTracking { return scrollView.setContentOffset(CGPoint(x: 0, y: screen.reach), animated: true) }
        if screen.isPinned, screen.text.isFirstResponder { return }
        super.revealCaret(animated: animated)
    }

    override var insetsKeyboard: Bool { false }

    /// Animated along with the keyboard, for the drawing to follow.
    private let follower = UIView()

    override func keyboardChanged(_ duration: TimeInterval, _ options: UIView.AnimationOptions) {
        (navigationController as? Sheet)?.covered = covered
        UIView.animate(withDuration: duration, delay: 0, options: options) { self.follower.center.y = self.covered } completion: { [weak self] _ in
            guard let self else { return }
            canvas.renderNow()
            revealCaret(animated: true)
            if covered > 0, screen.text.isFirstResponder { screen.text.scrollRangeToVisible(screen.text.selectedRange) }
        }
    }

    override var refreshes: Bool { false }

    private func preview() {
        previewing?.cancel()
        guard screen.mode != .write else { return }
        // An oversized paste can still be recovered, but isn't laid out.
        let markdown = form.quote.isOver ? "Shorten the story to continue previewing." : form.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let width = view.bounds.width - 28, zoom = screen.zoom
        previewing = Task { [weak self] in
            let preview = await Preview.make(markdown, story: true, x: 14, width: width, zoom: zoom)
            guard !Task.isCancelled else { return }
            self?.screen.preview = preview
            self?.canvas.requestRender()
        }
    }

    private func show(_ mode: WriterScreen.Mode) {
        screen.show(mode)
        if mode == .write { focus() } else { view.endEditing(true) }
        screen.preview = nil
        preview()
        canvas.requestRender()
        UIAccessibility.post(notification: .screenChanged, argument: nil)
    }

    override func accessibilityPerformEscape() -> Bool {
        if screen.mode == .preview { show(.write) } else { (navigationController as? Sheet)?.close() }
        return true
    }

    private func act(_ id: String) {
        guard !screen.isBusy else { return }
        if id.hasPrefix("url.") { return URL(string: String(id.dropFirst(4))).map { browse($0) } ?? () }
        switch id {
        case "writer.write": show(.write)
        case "writer.preview": show(.preview)
        case "writer.formatting": showFormatting()
        case "writer.post": publish(.post)
        case "writer.find": publish(.find)
        case "writer.anonymous": publish(.anonymous)
        case "draft.options":
            view.endEditing(true)
            draftOptions(form) { [weak self] in
                guard let self else { return }
                form.start()
                screen.fill()
                preview()
            }
        default: view.endEditing(true)
        }
    }

    private func publish(_ action: StoryForm.Action) {
        guard action == .find || !form.lock.isOn else { return Haptics.fail(view) }
        if let problem = form.problem(finding: action == .find) {
            Haptics.fail(view)
            if screen.mode != .write { show(.write) }
            let (message, field) = switch problem {
            case .title(let message): (message, screen.title)
            case .url(let message): (message, screen.url)
            case .text(let message): (message, screen.text)
            }
            screen.error = message
            _ = field.becomeFirstResponder()
            return
        }
        view.endEditing(true)
        let send = { [weak self] in
            guard let self else { return }
            screen.error = nil
            self.send(form, action, busy: { [weak self] in self?.setBusy($0) }, failed: { [weak self] in
                self?.screen.error = $0
                self?.canvas.requestRender()
                UIAccessibility.post(notification: .announcement, argument: $0)
            }, done: { [weak self] in
                guard let self else { return }
                finish($0, editing: form.editing?.id, over: origin)
            })
        }
        action == .anonymous ? confirmAnonymous(send) : send()
    }

    private func setBusy(_ busy: Bool) {
        screen.isBusy = busy
        for field in screen.fields { field.isEditable = !busy }
        canvas.requestRender()
    }

    private func showFormatting() {
        view.endEditing(true)
        func code(_ text: String) -> Markdown.Span { Markdown.Span(text: text, style: .code) }
        func plain(_ text: String) -> Markdown.Span { Markdown.Span(text: text) }
        Dialog.show(in: view.window ?? view, title: "Formatting a story", paragraphs: [
            Composer.inline,
            [code("## Heading"), plain(" or "), code("### Subheading"), plain(" on a new line. Use "), code("---"), plain(" on its own for a divider.")],
            [plain("Start list items with "), code("1."), plain(", "), code("-"), plain(", "), code("*"), plain(" or "), code("+"), plain(" and a space. Indent a sublist by one to three spaces.")],
            [plain("Write "), code("[label](https://example.com)"), plain(" or paste a URL. Up to 128 links are clickable.")],
            [plain("Start a line with "), code(">"), plain(" to quote or four spaces for code. Use three backticks on a line before and after a code block. Add a language such as "), code("go"), plain(", "), code("c"),
             plain(" or "), code("python"), plain(" after the opening backticks for highlighting.")],
        ], actions: [Dialog.Action(title: "Close")])
    }
}
