import MZCore
#if os(macOS)
import AppKit
#else
import PhotosUI
import UIKit
#endif
import UniformTypeIdentifiers

final class AccountViewController: CanvasViewController {
    private struct Draft {
        let name: String
        var stored = ""
        var art: Artwork?
        var bio, website: String?
        /// The version the text started from.
        var version: String?
    }

    /// Changes the member didn't save, so a stray swipe back loses nothing.
    private static var held: Draft?
    static func forget() { held = nil }

    private lazy var screen = AccountScreen(zoom: fit, scrollView: scrollView)
    private let client = MZClient()
    private var loading: Task<Void, Never>?
    private var opensEditor: Bool
    private let epoch = Session.shared.epoch
    /// Whether unsaved text may replace a profile that changed elsewhere, once the site has said so.
    private var takesVersion = false

    init(editing: Bool = false) {
        opensEditor = editing
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var address: String? { "/account" }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Account"
        page = screen
        screen.act = { [weak self] in self?.act($0) }
        screen.go = { [weak self] in self?.open($0) }
        for field in screen.fields { host(field) }
        #if os(iOS)
        scrollView.keyboardDismissMode = .interactive
        #endif
        for field in [screen.bio, screen.website] {
            field.edited = { [weak self] in
                self?.screen.setNeedsLayout()
                self?.canvas.requestRender()
            }
        }
        screen.website.submitted = { [weak self] in self?.submitProfile() }
        for (id, action) in [("telegram", "telegram.key"), ("rotate", "rotate.new"), ("export", "export.get"), ("everywhere", "everywhere.end")] {
            screen.keys[id]?.submitted = { [weak self] in self?.act(action) }
        }
    }

    override func resized() { screen.zoom = fit }

    isolated deinit { loading?.cancel() }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        if screen.page == nil { load() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // Leaving because the session ended must not bring back what that dropped.
        guard let page = screen.page, epoch == Session.shared.epoch else { return }
        var draft = Draft(name: page.name, stored: screen.editor?.stored ?? "", art: screen.editor?.draft)
        if let profile = page.profile {
            draft.version = profile.version
            if screen.bio.content != profile.bio { draft.bio = screen.bio.content }
            if screen.website.content != profile.website { draft.website = screen.website.content }
        }
        Self.held = draft.art == nil && draft.bio == nil && draft.website == nil ? nil : draft
    }

    override func viewerChanged() {
        // Accepting the rules says so too, for the same member.
        guard epoch != Session.shared.epoch else { return load() }
        Self.forget()
        navigationController?.leave(self)
    }

    override var typing: (field: any FormField, bottom: CGFloat)? {
        guard let field = screen.fields.first(where: \.hasFocus) else { return nil }
        // The whole form with its button, or as much of it as fits below the top of the field.
        let room = view.bounds.height - max(covered, view.safeAreaInsets.bottom) - view.safeAreaInsets.top - 16, frame = field.frame
        return (field, max(frame.maxY + 8, min(screen.end(of: field) ?? 0, frame.minY + room)))
    }

    #if os(iOS)
    override var keyCommands: [UIKeyCommand]? {
        guard screen.isEditing, typing == nil else { return super.keyCommands }
        return [UIKeyCommand(title: "Undo", action: #selector(undoStroke), input: "z", modifierFlags: .command), UIKeyCommand(title: "Redo", action: #selector(redoStroke), input: "z", modifierFlags: [.command, .shift])]
    }

    override var canBecomeFirstResponder: Bool { true }
    @objc private func undoStroke() { screen.editor?.undo() }
    @objc private func redoStroke() { screen.editor?.redo() }
    #else
    @objc func undo(_ sender: Any?) { typing == nil ? screen.editor?.undo() : view.window?.undoManager?.undo() }
    @objc func redo(_ sender: Any?) { typing == nil ? screen.editor?.redo() : view.window?.undoManager?.redo() }

    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo) where typing != nil: view.window?.undoManager?.canUndo == true
        case #selector(redo) where typing != nil: view.window?.undoManager?.canRedo == true
        case #selector(undo): screen.isEditing && screen.editor?.canUndo == true
        case #selector(redo): screen.isEditing && screen.editor?.canRedo == true
        default: true
        }
    }
    #endif

    // MARK: Loading

    @concurrent private static func read(_ html: Data) async throws -> (AccountPage?, Viewer) {
        let viewer = try MZParser.viewer(html)
        if case .guest = viewer { return (nil, viewer) }
        return (try MZParser.account(html), viewer)
    }

    private func fetch() async throws {
        let epoch = Session.shared.epoch, (page, viewer) = try await Self.read(try await client.load("/account"))
        guard !Task.isCancelled, epoch == Session.shared.epoch else { return }
        Session.shared.receive(viewer, from: epoch)
        if let page { show(page) }
    }

    private func load() {
        loading?.cancel()
        screen.hasFailed = false
        loading = Task { [weak self] in
            do { try await self?.fetch() } catch {
                guard let self, !Task.isCancelled else { return }
                screen.hasFailed = screen.page == nil
                askRules(error)
            }
            self?.canvas.requestRender()
        }
    }

    override func refresh() async -> Bool {
        loading?.cancel()
        do { try await fetch() } catch {
            askRules(error)
            return false
        }
        screen.hasFailed = false
        return true
    }

    /// Shows what the site has now under anything the member has not saved.
    private func show(_ page: AccountPage) {
        let old = screen.page, held = old == nil && Self.held?.name == page.name ? Self.held : nil
        if let profile = page.profile {
            if old == nil || screen.bio.content == old?.profile?.bio ?? "" { screen.bio.content = held?.bio ?? profile.bio }
            if old == nil || screen.website.content == old?.profile?.website ?? "" { screen.website.content = held?.website ?? profile.website }
        }
        screen.page = page
        if let old = old?.profile, let new = page.profile, !takesVersion, (screen.bio.content, screen.website.content) != (new.bio, new.website) { screen.page?.profile?.version = old.version }
        if let held, held.bio != nil || held.website != nil, let version = held.version { screen.page?.profile?.version = version }
        takesVersion = false
        if page.telegram != .available { screen.telegram = nil }
        if let drawing = page.drawing {
            if let editor = screen.editor { editor.rebase(drawing) } else {
                let editor = AvatarEditor(name: page.name, drawing: drawing, device: canvas.renderContext.atlas.device)
                install(editor)
                if let held, let art = held.art {
                    editor.resume(art, replacing: held.stored)
                    opensEditor = true
                }
            }
            if opensEditor { toggleEditor(true) }
            opensEditor = false
        } else if let editor = screen.editor {
            for view in editor.views { view.removeFromSuperview() }
            screen.isEditing = false
            screen.editor = nil
        }
        canvas.requestRender()
    }

    private func install(_ editor: AvatarEditor) {
        screen.editor = editor
        for view in editor.views { scrollView.addSubview(view) }
        screen.isEditing = false
        canvas.accessibleViews = scrollView.space.subviews.filter { $0 is any FormField || $0 is UISlider }
        editor.changed = { [weak self] in self?.canvas.requestRender() }
        editor.resized = { [weak self] in
            self?.screen.setNeedsLayout()
            self?.canvas.requestRender()
        }
        editor.pick = { [weak self] in self?.pickPhoto() }
        editor.framed = { [weak self] in
            guard let self else { return }
            canvas.renderNow()
            reveal(screen.editorTop + screen.chromeHeight - 10)
        }
        editor.save = { [weak self] in self?.saveAvatar() }
        editor.close = { [weak self] in self?.toggleEditor(false) }
    }

    /// The site asks for a reload when something changed since the page was read.
    private static func isConflict(_ notice: String) -> Bool { notice.localizedCaseInsensitiveContains("reload") }

    // MARK: Avatar

    func edit() { if screen.editor != nil, !screen.isEditing { toggleEditor(true) } }

    private func toggleEditor(_ isOpen: Bool) {
        view.endEditing(true)
        screen.isEditing = isOpen
        canvas.renderNow()
        guard isOpen else { return reveal(0) }
        reveal(screen.editorTop + screen.chromeHeight - 10)
    }

    private func reveal(_ y: CGFloat) {
        let limit = max(0, scrollView.contentSize.height - scrollView.bounds.height)
        scrollView.setContentOffset(CGPoint(x: 0, y: min(y, limit)), animated: true)
    }

    /// Scrolls just enough to show a section, or its top when it is too tall.
    private func reveal(section id: String) {
        canvas.renderNow()
        guard let section = screen.section(id) else { return }
        let offset = scrollView.contentOffset.y, top = offset + view.safeAreaInsets.top + 8, floor = offset + view.bounds.height - view.safeAreaInsets.bottom - 8
        let delta = section.lowerBound < top ? section.lowerBound - top : min(section.lowerBound - top, max(0, section.upperBound - floor))
        if abs(delta) > 1 { reveal(offset + delta) }
    }

    private func read(_ data: Data?, for ticket: Int) async {
        let photo: Result<AvatarEditor.Photo, AvatarEditor.Photo.Problem>
        if let data {
            do throws(AvatarEditor.Photo.Problem) { photo = .success(try await AvatarEditor.Photo.read(data)) } catch { photo = .failure(error) }
        } else {
            photo = .failure(.init(message: "Could not read that photo. Try a different PNG or JPEG."))
        }
        screen.editor?.open(photo, for: ticket)
    }

    #if os(macOS)
    private func pickPhoto() {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .OK, let url = panel.url, let self, let ticket = screen.editor?.reading() else { return }
            Task { await self.read(await Self.contents(url), for: ticket) }
        }
    }

    @concurrent private static func contents(_ url: URL) async -> Data? { try? Data(contentsOf: url) }
    #else
    private func pickPhoto() {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        // Turns HEIC into JPEG, as Safari does for the site.
        configuration.preferredAssetRepresentationMode = .compatible
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider, let editor = screen.editor else { return }
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }, type = types.first { $0.conforms(to: .jpeg) || $0.conforms(to: .png) } ?? .image
        let ticket = editor.reading()
        _ = provider.loadDataRepresentation(for: type) { [weak self] data, _ in
            Task { @MainActor in await self?.read(data, for: ticket) }
        }
    }
    #endif

    private func saveAvatar() {
        guard let editor = screen.editor, !editor.isSaving, let page = screen.page, let art = editor.finished() else { return }
        let stored = editor.stored, epoch = Session.shared.epoch
        editor.message = nil
        editor.isSaving = true
        Task { [weak self] in
            var problem: String?
            do { try await MZClient().saveAvatar(art, replacing: stored, csrf: page.csrf) } catch {
                problem = switch error {
                case ClientError.refused(let notice): notice
                case ClientError.status: "Could not save your avatar. Try again."
                default: "Connection interrupted. Check your profile before retrying."
                }
            }
            guard let self, epoch == Session.shared.epoch else { return }
            editor.isSaving = false
            if let problem {
                Haptics.fail(view)
                editor.message = problem
                editor.isWarned = Self.isConflict(problem)
                UIAccessibility.post(notification: .announcement, argument: problem)
                return
            }
            Haptics.confirm(view)
            editor.saved(art)
            toggleEditor(false)
            toast?.show("Avatar saved")
            announce(story: 0, isStory: true)
            load()
        }
    }

    // MARK: Actions

    private func act(_ id: String) {
        let parts = id.split(separator: ".").map(String.init)
        switch id {
        case "account", "profile", "profile.view": showAccount()
        case "login": logIn()
        case "retry": load()
        case "saved", "replies": open(MZClient.site.appending(path: id))
        case "posts": open(MZClient.site.appending(path: "activity"))
        case "edit": toggleEditor(!screen.isEditing)
        case "profile.save": saveProfile()
        case "logout": confirmLogOut()
        case "delete": visit("/account/delete")
        case "send": visit("/account")
        case "rotate.copy": copy(screen.offer?.key)
        case "telegram.copy": copy((screen.telegram?.secret).map { "/start " + $0 })
        case "rotate.saved": screen.hasSavedKey.toggle()
        case "telegram.key": act(screen.page?.telegram == .linked ? "telegram.unlink" : "telegram.confirm")
        case "rotate.new", "rotate.confirm", "export.get", "everywhere.end", "telegram.link", "telegram.confirm", "telegram.unlink": secure(id)
        default:
            guard parts.count == 2, let page = screen.page else {
                view.endEditing(true)
                return
            }
            switch (parts[0], Int(parts[1])) {
            case ("open", _):
                screen.toggle(parts[1])
                reveal(section: parts[1])
            case ("notice", let n?): visit(page.notices[n].path)
            case ("moderation", let n?): visit(page.moderation[n].path)
            default: view.endEditing(true)
            }
        }
    }

    /// A page only the site has, signed in.
    private func visit(_ path: String) {
        let site = LoginViewController(path) { [weak self] in self?.load() }
        present(site.framed, animated: true)
    }

    private func copy(_ secret: String?) {
        guard let secret else { return }
        UIPasteboard.general.string = secret
        Haptics.tap(view)
        toast?.show("Copied")
    }

    private func send(_ id: String, unsure: String = "Connection interrupted. Reload to check before trying again.", _ work: @escaping (MZClient, String) async throws -> Void) {
        guard screen.busy == nil, let page = screen.page else { return }
        view.endEditing(true)
        screen.busy = id
        let epoch = Session.shared.epoch, client = client
        Task { [weak self] in
            do { try await work(client, page.csrf) } catch {
                if epoch == Session.shared.epoch { self?.fail(error, unsure: unsure) }
            }
            self?.screen.busy = nil
            self?.canvas.requestRender()
        }
    }

    /// Done on the keyboard, which only puts it away when nothing changed.
    private func submitProfile() {
        guard let profile = screen.page?.profile, (screen.bioText, screen.websiteText) != (profile.bio, profile.website) else {
            view.endEditing(true)
            return
        }
        saveProfile()
    }

    private func saveProfile() {
        guard let profile = screen.page?.profile else { return }
        let bio = screen.bioText, website = screen.websiteText, typed = (screen.bio.content, screen.website.content)
        guard bio.unicodeScalars.count <= 160 else {
            Haptics.fail(view)
            toast?.show("Use at most 160 characters.")
            _ = screen.bio.focus()
            return
        }
        send("profile") { [weak self] client, csrf in
            do { try await client.saveProfile(bio: bio, website: website, version: profile.version, csrf: csrf) } catch {
                if case ClientError.refused(let notice) = error { self?.takesVersion = Self.isConflict(notice) }
                throw error
            }
            self?.takesVersion = true
            guard let self else { return }
            Haptics.confirm(view)
            if screen.bio.content == typed.0 { screen.bio.content = bio }
            if screen.website.content == typed.1 { screen.website.content = website }
            screen.page?.profile?.bio = bio
            screen.page?.profile?.website = website
            toast?.show("Profile saved")
            announce(story: 0)
            // The next save needs the version this one made.
            try? await fetch()
        }
    }

    private func secure(_ id: String) {
        let section = String(id.split(separator: ".")[0]), field = screen.keys[section], key = field?.content ?? ""
        if id != "telegram.link", id != "rotate.confirm", key.isEmpty {
            Haptics.fail(view)
            _ = field?.focus()
            return
        }
        guard id != "rotate.confirm" || screen.hasSavedKey else { return Haptics.fail(view) }
        let code = screen.code.content
        if id == "telegram.confirm", code.count != 8 {
            Haptics.fail(view)
            _ = screen.code.focus()
            return
        }
        let epoch = Session.shared.epoch, closings = screen.closings[section]
        // What arrives after its section closed is dropped, as closing drops what it showed.
        let isOpen = { [weak self] in self?.screen.closings[section] == closings }
        send(id) { [weak self] client, csrf in
            switch id {
            case "rotate.new":
                let offer = try await client.newKey(replacing: key, csrf: csrf)
                guard isOpen() else { return }
                self?.screen.offer = offer
                self?.screen.hasSavedKey = false
                field?.text = nil
                self?.reveal(section: section)
            case "rotate.confirm":
                guard let offer = self?.screen.offer else { return }
                try await client.confirm(offer, csrf: csrf)
                self?.screen.offer = nil
                self?.finish(section, "Access key replaced")
                try? await self?.fetch()
            case "export.get":
                let data = try await client.export(key: key, csrf: csrf)
                guard epoch == Session.shared.epoch else { return }
                self?.screen.shut(section)
                self?.export(data)
            case "everywhere.end":
                try await client.logOutEverywhere(key: key, csrf: csrf)
                guard epoch == Session.shared.epoch else { return }
                self?.navigationController?.popToRootViewController(animated: true)
                Session.shared.ended()
            case "telegram.link":
                let link = try await client.linkTelegram(csrf: csrf)
                guard isOpen() else { return }
                self?.screen.telegram = link
                self?.reveal(section: section)
            case "telegram.confirm":
                try await client.confirmTelegram(code: code, key: key, csrf: csrf)
                self?.screen.code.text = nil
                self?.screen.telegram = nil
                self?.screen.page?.telegram = .linked
                self?.finish(section, "Telegram linked")
                try? await self?.fetch()
            default:
                try await client.unlinkTelegram(key: key, csrf: csrf)
                self?.screen.page?.telegram = .available
                self?.finish(section, "Telegram disconnected")
                try? await self?.fetch()
            }
        }
    }

    private func finish(_ section: String, _ message: String) {
        screen.shut(section)
        Haptics.confirm(view)
        toast?.show(message)
    }

    private func export(_ data: Data) {
        let file = URL.temporaryDirectory.appending(path: "macchinazero.json")
        guard (try? data.write(to: file, options: .guarded)) != nil else { return }
        export(file)
    }
}

#if os(iOS)
extension AccountViewController: PHPickerViewControllerDelegate {}

extension CanvasViewController {
    /// Hands a file to the share sheet. It goes away with it.
    func export(_ file: URL) {
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
        sheet.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: file) }
        present(sheet, animated: true)
    }
}
#endif

extension Data.WritingOptions {
    /// Only readable while the device is unlocked, where files can be.
    static var guarded: Self {
        #if os(iOS)
        .completeFileProtection
        #else
        .atomic
        #endif
    }
}

#if os(macOS)
extension AccountViewController: NSUserInterfaceValidations {}
#endif
