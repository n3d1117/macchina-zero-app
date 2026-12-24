import MZCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Drafts of the story editor, one per account and community, or per edited story.
nonisolated enum DraftStore {
    struct Draft: Codable, Sendable {
        var title, url, text: String
        var version: Int?
        var time: Date
    }

    private static let queue = DispatchQueue(label: "drafts", qos: .userInitiated)
    private static let folder = URL.applicationSupportDirectory.appending(path: "Drafts")
    private static let lifetime: TimeInterval = 30 * 86400

    private static func file(_ key: String) -> URL { folder.appending(path: key + ".json") }

    static func load(_ key: String) -> Draft? {
        queue.sync {
            guard let data = try? Data(contentsOf: file(key)), let draft = try? JSONDecoder().decode(Draft.self, from: data) else { return nil }
            guard draft.time.timeIntervalSinceNow > -lifetime else {
                try? FileManager.default.removeItem(at: file(key))
                return nil
            }
            return draft
        }
    }

    static func save(_ draft: Draft, _ key: String) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            queue.async {
                done.resume(with: Result {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try JSONEncoder().encode(draft).write(to: file(key), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                })
            }
        }
    }

    static func remove(_ key: String) { queue.async { try? FileManager.default.removeItem(at: file(key)) } }
    static func clear() { queue.async { try? FileManager.default.removeItem(at: folder) } }
}

/// A story's fields, price and draft.
final class StoryForm {
    static let tiers = [(limit: 5000, price: 4), (limit: 20000, price: 6), (limit: 50000, price: 8), (limit: 100_000, price: 10)]
    static let base = 4
    /// Text of forms left without publishing, so a stray swipe back loses nothing.
    private static var held: [String: DraftStore.Draft] = [:]

    static func forget() {
        held = [:]
        DraftStore.clear()
    }

    let community: String
    let editing: EditForm?
    let duplicate: Duplicate?
    private let key: String

    var title: String { didSet { if title != oldValue { edited() } } }
    var url: String { didSet { if url != oldValue { edited() } } }
    var text: String {
        didSet {
            guard text != oldValue else { return }
            length = Self.length(text)
            edited()
        }
    }
    private(set) var length: Int
    var isBusy = false
    let lock = PostLock()
    var changed: () -> Void = {}
    var ticked: () -> Void = {}

    init(community: String, editing: EditForm? = nil, duplicate: Duplicate? = nil) {
        (self.community, self.editing, self.duplicate) = (community, editing, duplicate)
        let account = if case .member(let account) = Session.shared.state { account.name } else { "" }
        key = account + (editing.map { "-edit-\($0.id)" } ?? duplicate.map { "-separate-\($0.reviewed)" } ?? "-in-\(community)")
        (title, url, text) = (editing?.title ?? duplicate?.title ?? "", editing?.url ?? duplicate?.url ?? "", editing?.text ?? duplicate?.text ?? "")
        if let held = Self.held[key], held.version == editing?.version { (title, url, text) = (held.title, held.url, held.text) }
        length = Self.length(text)
        lock.changed = { [weak self] in self?.changed() }
        lock.ticked = { [weak self] in self?.ticked() }
        NotificationCenter.default.addObserver(self, selector: #selector(resigned), name: UIApplication.willResignActiveNotification, object: nil)
    }

    private static func length(_ text: String) -> Int { text.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count }

    var isUntouched: Bool {
        if let editing { return title == editing.title && text == editing.text }
        if let duplicate { return title == duplicate.title && text == duplicate.text }
        return title.isEmpty && url.isEmpty && text.isEmpty
    }

    // MARK: Price

    struct Quote {
        var limit = 0, charge = 0, extra = 0
        var isOver = false, isShort = false, findsLink = false
        var canPost = false, canPostAnonymously = false, showsPost = true
        var hint = ""
        /// The hint is a problem to fix.
        var isWarning = false
    }

    /// The rules of the site's `story.js`.
    var quote: Quote {
        let account: Account? = if case .member(let account) = Session.shared.state { account } else { nil }
        let balance = account?.balance ?? 0, paid = editing?.paid ?? 0, tiers = Self.tiers
        let link = !url.allSatisfy(\.isWhitespace), titled = !title.allSatisfy(\.isWhitespace), looksUp = editing == nil && duplicate == nil && balance < Self.base
        var quote = Quote()
        quote.limit = link ? tiers[0].limit : tiers[tiers.count - 1].limit
        quote.isOver = length > quote.limit
        let tier = tiers.first { min(length, quote.limit) <= $0.limit }!
        quote.charge = max(0, tier.price - paid)
        quote.extra = paid == 0 ? tier.price - Self.base : 0
        quote.isShort = quote.charge > balance
        quote.findsLink = looksUp && link
        quote.showsPost = !(looksUp && link && (quote.isShort || !titled))
        quote.canPost = !quote.isOver && !quote.isShort
        quote.canPostAnonymously = !quote.isOver && balance >= 12 && (titled || !looksUp)
        quote.isWarning = quote.isOver || (quote.isShort && quote.showsPost)
        func format(_ n: Int) -> String { n.formatted(.number.locale(Locale(identifier: "en_US"))) }
        if quote.isOver {
            let over = length - quote.limit
            quote.hint = "Remove \(format(over)) character\(over == 1 ? "" : "s")" + (link && paid == 0 && length <= tiers[tiers.count - 1].limit ? " or clear the URL." : ".")
        } else if quote.findsLink, !quote.isShort, !titled {
            quote.hint = "Add a title to publish a new story."
        } else if quote.findsLink, quote.isShort {
            quote.hint = "Find an existing discussion for free."
        } else if quote.isShort {
            quote.hint = "You need \(quote.charge - balance) more streetcred for this length."
        } else if link {
            quote.hint = "Stories with a URL can include up to 5,000 characters."
        } else if let n = tiers.firstIndex(where: { $0.price > max(paid, tier.price) }) {
            quote.hint = "Price increases by \(tiers[n].price - tiers[n - 1].price) at \(format(tiers[n - 1].limit + 1)) characters."
        } else if paid > 0 {
            quote.hint = quote.charge > 0 ? "You only pay the difference for the longer story." : "You’ve already paid for this length."
        } else {
            quote.hint = "The price stays the same up to 100,000 characters."
        }
        return quote
    }

    var count: String { [length, quote.limit].map { $0.formatted(.number.locale(Locale(identifier: "en_US"))) }.joined(separator: " / ") }

    /// What stops the story from being sent, and the field to fix.
    enum Problem { case title(String), url(String), text(String) }

    func problem(finding: Bool = false) -> Problem? {
        let link = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !finding, title.allSatisfy(\.isWhitespace) { return .title("Add a title.") }
        if editing == nil, !link.isEmpty, !(link.lowercased().hasPrefix("https://") || link.lowercased().hasPrefix("http://")) || URL(string: link)?.host() == nil && !link.isEmpty { return .url("Enter a URL that starts with https://") }
        if quote.isOver { return .text(quote.hint) }
        if link.isEmpty, length == 0 { return .text("Add a URL or write some text.") }
        return nil
    }

    // MARK: Publishing

    enum Action { case post, anonymous, find }

    /// Sends the story. Nil once an edit is saved.
    func send(_ action: Action, csrf: String) async throws -> MZClient.Published? {
        save()
        let quote = quote
        if let editing {
            try await MZClient().editStory(editing.id, version: editing.version, title: title, text: text, price: quote.charge, csrf: csrf)
            return nil
        }
        let publishing: MZClient.Publishing = if let duplicate, let confirmation = duplicate.confirmation {
            .separate(price: duplicate.price, anonymous: duplicate.isAnonymous, confirmation: confirmation, reviewed: duplicate.reviewed)
        } else {
            action == .find ? .find : .post(price: quote.charge, anonymous: action == .anonymous)
        }
        return try await MZClient().submit(.init(community: community, title: title, url: url, text: text), publishing, csrf: csrf)
    }

    /// Only the site's confirmation clears the draft.
    func published() {
        isOwned ? DraftStore.remove(key) : ()
        saving?.cancel()
        (isActive, isDirty, isOwned, isDone) = (false, false, false, true)
        Self.held[key] = nil
    }

    // MARK: Draft

    private(set) var isActive = false
    private(set) var autosaves = true
    private(set) var status = ""
    private(set) var isSaved = false
    private var isDirty = false
    /// The stored draft is this form's own.
    private var isOwned = false
    private var isDone = false
    private var saving: Task<Void, Never>?

    var offer: DraftStore.Draft? { isActive || duplicate != nil ? nil : DraftStore.load(key) }
    func isStale(_ draft: DraftStore.Draft) -> Bool { editing != nil && draft.version != editing?.version }

    private func say(_ status: String, saved: Bool = false) {
        (self.status, isSaved) = (status, saved)
        changed()
    }

    private func pause(_ reason: String) {
        autosaves = false
        say(reason)
    }

    private func edited() {
        changed()
        guard isActive else { return }
        isDirty = true
        guard autosaves else { return }
        say("Saving on this device…")
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { self?.save() }
        }
    }

    @objc private func resigned() { save() }

    func save() {
        saving?.cancel()
        guard isActive, autosaves, isDirty else { return }
        isDirty = false
        guard !isUntouched else {
            if isOwned { DraftStore.remove(key) }
            isOwned = false
            return say("Autosave on this device")
        }
        isOwned = true
        let draft = DraftStore.Draft(title: title, url: url, text: text, version: editing?.version, time: .now), key = key
        Task { [weak self] in
            do {
                try await DraftStore.save(draft, key)
                guard let self, isActive, !isDirty, autosaves else { return }
                say("Saved on this device · " + draft.time.formatted(date: .omitted, time: .shortened), saved: true)
            } catch { self?.pause("Not saved. Download a copy.") }
        }
    }

    /// Keeps what the draft doesn't when the editor goes away.
    func hold() {
        save()
        guard !isDone else { return }
        Self.held[key] = isUntouched || isOwned && autosaves ? nil : DraftStore.Draft(title: title, url: url, text: text, version: editing?.version, time: .now)
    }

    func start(_ draft: DraftStore.Draft? = nil) {
        guard !isActive, duplicate == nil else { return }
        let other = draft == nil && DraftStore.load(key) != nil
        if let draft {
            title = draft.title
            if editing == nil { url = draft.url }
            text = draft.text
        }
        isActive = true
        if let draft {
            isOwned = true
            say("Saved on this device · " + draft.time.formatted(date: .omitted, time: .shortened), saved: true)
        } else if other {
            pause("Another draft is saved. Autosave off.")
        } else {
            say("Autosave on this device")
            if !isUntouched { edited() }
        }
    }

    func stopSaving() {
        saving?.cancel()
        if isOwned { DraftStore.remove(key) }
        isOwned = false
        isDirty = !isUntouched
        pause("Autosave off")
    }

    var replacesAnother: Bool { !isOwned && DraftStore.load(key) != nil }

    func resumeSaving() {
        (autosaves, isDirty) = (true, true)
        save()
    }

    func discard() {
        saving?.cancel()
        if isOwned { DraftStore.remove(key) }
        (isActive, autosaves, isDirty, isOwned, status) = (false, true, false, false, "")
        (title, url, text) = (editing?.title ?? "", editing?.url ?? "", editing?.text ?? "")
        Self.held[key] = nil
        changed()
    }

    static func markdown(_ title: String, _ url: String, _ text: String) -> URL? {
        let file = FileManager.default.temporaryDirectory.appending(path: "macchinazero.md")
        let source = [title.isEmpty ? "" : "# " + title, url, text].filter { !$0.isEmpty }.joined(separator: "\n\n")
        return (try? Data(source.utf8).write(to: file, options: .atomic)).map { file }
    }
}

/// A formatted draft, laid out off the main thread.
nonisolated struct Preview: @unchecked Sendable {
    let markdown: String
    let ink: Ink
    let height: CGFloat

    @concurrent static func make(_ markdown: String, story: Bool, x: CGFloat, width: CGFloat, zoom: Zoom) async -> Preview {
        var flow = Flow(zoom)
        flow.blocks(Markdown.parse(markdown.trimmingCharacters(in: .newlines), story: story), x: x, width: width)
        return Preview(markdown: markdown, ink: flow.ink, height: flow.y)
    }
}
