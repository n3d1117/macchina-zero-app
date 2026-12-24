import Foundation

public struct ChatPage: Sendable, Decodable {
    public struct Line: Sendable, Decodable {
        public var id, name, text: String
        /// Only the reactions are new.
        public var isChange: Bool
        /// A moderator took it away, and only its place is left.
        public var isRemoved: Bool
        public var counts: [Int]
        public var mine: ReactionKind?
        /// The messages that mentions point at, by `name.ordinal`.
        public var refs: [String: String]

        private enum CodingKeys: String, CodingKey { case id = "ID", name = "Name", text = "Text", isChange = "Change", counts = "Counts", mine = "Mine", refs = "Refs", isRemoved = "Removed" }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            name = try c.decode(String.self, forKey: .name)
            text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
            isChange = try c.decodeIfPresent(Bool.self, forKey: .isChange) ?? false
            isRemoved = try c.decodeIfPresent(Bool.self, forKey: .isRemoved) ?? false
            counts = try c.decode([Int].self, forKey: .counts)
            mine = try c.decodeIfPresent(String.self, forKey: .mine).flatMap(ReactionKind.init)
            refs = Dictionary((try c.decodeIfPresent(String.self, forKey: .refs) ?? "").split(separator: ",").compactMap { ref in
                ref.firstIndex(of: "=").map { (String(ref[..<$0]), String(ref[ref.index(after: $0)...])) }
            }, uniquingKeysWith: { first, _ in first })
        }
    }

    public struct News: Sendable, Decodable {
        public var time: Int
        public var title, path: String
        private enum CodingKeys: String, CodingKey { case time = "Time", title = "Title", path = "URL" }
    }

    /// A vote on banning someone from the room for an hour.
    public struct Vote: Sendable, Hashable, Decodable {
        public var id, target: String
        public var source: String?
        public var ends, yes, need: Int
        public var passed, voted, late: Bool
        private enum CodingKeys: String, CodingKey {
            case id = "ID", target = "Target", source = "Source", ends = "Ends", yes = "Yes", need = "Need", passed = "Passed", voted = "Voted", late = "Late"
        }
    }

    public var vote: Vote?
    public var balance: Int?
    public var now, active: Int
    /// When the member goes back to only reading, or zero if they do already.
    public var passUntil: Int
    public var cursor, first, revision: String
    /// The first message the room still has.
    public var oldest: String
    public var more: Bool
    /// Too much has happened since the cursor, so this starts over.
    public var isReset: Bool
    public var lines: [Line]
    public var avatars: [String: Avatar]
    /// Nil when it is the same as last time.
    public var news: [News]?
    public var muted: [String]?

    private enum CodingKeys: String, CodingKey {
        case vote = "Ballot", balance = "Balance", now = "Now", active = "Active", cursor = "Cursor", first = "First", revision = "Revision", more = "More", lines = "Lines", avatars = "Avatars", news = "News", passUntil = "PassUntil", oldest = "Oldest", isReset = "Reset", muted = "Muted"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        vote = try c.decodeIfPresent(Vote.self, forKey: .vote)
        balance = try c.decodeIfPresent(Int.self, forKey: .balance)
        now = try c.decode(Int.self, forKey: .now)
        active = try c.decode(Int.self, forKey: .active)
        cursor = try c.decode(String.self, forKey: .cursor)
        first = try c.decode(String.self, forKey: .first)
        revision = try c.decode(String.self, forKey: .revision)
        more = try c.decode(Bool.self, forKey: .more)
        lines = try c.decodeIfPresent([Line].self, forKey: .lines) ?? []
        avatars = (try c.decodeIfPresent([String: String].self, forKey: .avatars) ?? [:]).compactMapValues { MZParser.avatar($0.utf8) }
        news = try c.decodeIfPresent([News].self, forKey: .news)
        passUntil = try c.decodeIfPresent(Int.self, forKey: .passUntil) ?? 0
        oldest = try c.decodeIfPresent(String.self, forKey: .oldest) ?? ""
        isReset = try c.decodeIfPresent(Bool.self, forKey: .isReset) ?? false
        muted = try c.decodeIfPresent([String].self, forKey: .muted)
    }
}

/// What the room's own page tells: who may remove messages, and what taking part costs and includes.
public struct ChatTerms: Sendable, Hashable {
    public var moderates = false
    public var cost = 1
    public var included = 480
    public init() {}
}

public struct ChatProfile: Sendable, Hashable, Decodable {
    public var joined, bio: String
    private enum CodingKeys: String, CodingKey { case joined = "Joined", bio = "Bio" }
}

public enum ChatAction: Sendable, Hashable {
    case read, older
    case send(text: String, refs: String, nonce: String?)
    case react(String, ReactionKind?)
    case remove(String)
    case requestBan(String)
    case supportBan(String)
    case join(cost: Int)
    case mute(String), unmute(String)

    var form: [(String, String)] {
        switch self {
        case .read: [("op", "read")]
        case .older: [("op", "older")]
        case .send(let text, let refs, let nonce): [("op", "send"), ("text", text), ("refs", refs)] + (nonce.map { [("cost", "3"), ("nonce", $0)] } ?? [])
        case .react(let id, let kind): [("op", "react"), ("id", id), ("kind", kind?.rawValue ?? "")]
        case .remove(let id): [("op", "remove"), ("id", id)]
        case .requestBan(let id): [("op", "request-ban"), ("id", id)]
        case .supportBan(let id): [("op", "support-ban"), ("id", id)]
        case .join(let cost): [("op", "join"), ("cost", String(cost))]
        case .mute(let name): [("op", "mute"), ("target", name)]
        case .unmute(let name): [("op", "unmute"), ("target", name)]
        }
    }
}

public struct ChatError: Error, Hashable, Sendable {
    public var status: Int
    public var notice: String
    /// Seconds until the room takes the member back.
    public var wait: Int?

    /// The room is closed to this member, at least for now.
    public var isFinal: Bool { status == 401 || status == 403 }
    /// The time to take part has run out.
    public var isExpired: Bool { status == 402 }
}

public enum ChatText {
    public static let limit = 1600
    static let token = try! NSRegularExpression(pattern: #"@([A-Za-z0-9][A-Za-z0-9_]{2,15})(?![\p{L}\p{N}_])"#)

    static func isBlank(_ line: some Collection<Unicode.Scalar>) -> Bool {
        line.allSatisfy { $0.properties.isWhitespace || $0.properties.generalCategory == .format || $0 == "\u{2800}" || $0 == "\u{3164}" }
    }
    public static func isBlank(_ line: String) -> Bool { isBlank(line.unicodeScalars) }

    /// Whether sending the text costs streetcred, by the server's count of characters and nonempty lines.
    public static func isLong(_ text: String, included: Int = ChatTerms().included) -> Bool {
        let scalars = Array(text.replacing("\r\n", with: "\n").unicodeScalars)
        guard let first = scalars.firstIndex(where: { !$0.properties.isWhitespace }), let last = scalars.lastIndex(where: { !$0.properties.isWhitespace }) else { return false }
        var visible = 0, length = 0, hasGap = false
        for line in scalars[first...last].split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\u{2028}" || $0 == "\u{2029}" }) {
            if isBlank(line) {
                hasGap = visible > 0
                continue
            }
            length += (visible > 0 ? 1 : 0) + (hasGap ? 1 : 0) + line.count
            visible += 1
            hasGap = false
        }
        return visible > 3 || length > included
    }

    public struct Mention: Sendable, Hashable {
        public var range: NSRange
        public var name: String
        /// Part of a longer word or address, so it only counts towards the ordinals.
        public var isPlain: Bool
    }

    public static func mentions(in text: String) -> [Mention] {
        guard text.utf8.contains(0x40) else { return [] }
        let ns = text as NSString
        return token.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match in
            let at = match.range.location, before = at > 0 ? ns.substring(with: ns.rangeOfComposedCharacterSequence(at: at - 1)).unicodeScalars.last : nil
            return Mention(range: match.range, name: ns.substring(with: match.range(at: 1)).lowercased(), isPlain: before.map { isWord($0) || "@/\\".unicodeScalars.contains($0) } ?? false)
        }
    }

    static func isWord(_ c: Unicode.Scalar) -> Bool {
        switch c.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber, .letterNumber, .otherNumber: true
        default: c == "_"
        }
    }

    /// Which of the site's nine colours a name wears.
    public static func color(_ name: String) -> Int { Int(name.utf16.reduce(UInt32(0)) { $0 &* 31 &+ UInt32($1) } % 9) }
}

/// The room as this member sees it: its latest messages and Home news, in order.
public struct ChatLog: Sendable {
    public struct Row: Sendable, Hashable, Identifiable {
        public var id: String
        public var time: Int
        public var sequence: Int
        /// Empty for news and for messages that were removed.
        public var name: String
        public var text: String
        public var counts: [Int] = []
        public var mine: ReactionKind?
        public var refs: [String: String] = [:]
        public static let mark = Row(id: "mark", time: 0, sequence: 0, name: "", text: "New messages")
        public var isNews: Bool { id.hasPrefix("/") }
        public var isRemoved: Bool { name.isEmpty && !isNews }
    }

    public struct Change: Sendable {
        public var added: Set<String> = []
        public var updated: Set<String> = []
        public var removed: Set<String> = []
        /// Messages that arrived live, rather than as history.
        public var fresh: Set<String> = []
        /// Who is silenced, or where the new messages start.
        public var isRearranged = false
        public var isEmpty: Bool { added.isEmpty && updated.isEmpty && removed.isEmpty && !isRearranged }
    }

    public private(set) var rows: [Row] = []
    public private(set) var avatars: [String: Avatar] = [:]
    public private(set) var cursor = ""
    /// Where the history above starts, empty once all of it is here.
    public private(set) var older = ""
    public private(set) var oldest = ""
    public private(set) var revision = ""
    public private(set) var active: Int?
    public private(set) var vote: ChatPage.Vote?
    public private(set) var passUntil = 0
    public private(set) var muted: Set<String> = []
    /// The first message the member has missed.
    public private(set) var mark: String?
    /// The member's own messages are never new to them.
    public var me = ""
    /// How far the server's clock is ahead, in milliseconds.
    public private(set) var offset = 0
    private var isLive = false
    /// The last event seen before the member looked away, empty while they watch.
    private var away = ""
    private var head = "0-0"
    private var isCurrent = false

    public init() {}

    /// Milliseconds from an id like `1798071999655-0`, and its place among the same millisecond.
    public static func position(_ id: String) -> (time: Int, sequence: Int) {
        let parts = id.split(separator: "-")
        return (parts.first.flatMap { Int($0) } ?? 0, parts.count > 1 ? Int(parts[1]) ?? 0 : 0)
    }

    static func isEarlier(_ id: String, than bound: String) -> Bool { position(id) < position(bound) }

    /// News from before this would stand above messages that are not here yet.
    public var floor: Int { Self.position(older.isEmpty ? oldest : older).time }

    /// Without who is silenced, nor ways to their messages.
    public var visible: [Row] {
        guard !muted.isEmpty else { return rows }
        return rows.compactMap { row in
            guard !muted.contains(row.name) else { return nil }
            guard !row.refs.isEmpty else { return row }
            var row = row
            row.refs = row.refs.filter { ref in !muted.contains(String(ref.key.prefix { $0 != "." })) }
            return row
        }
    }

    public func index(of id: String) -> Int? {
        guard !id.hasPrefix("/") else { return rows.firstIndex { $0.id == id } }
        let (time, sequence) = Self.position(id)
        var n = end(time, sequence) - 1
        while n >= 0, rows[n].time == time, rows[n].sequence == sequence {
            if rows[n].id == id { return n }
            n -= 1
        }
        return nil
    }
    public subscript(id: String) -> Row? { index(of: id).map { rows[$0] } }

    /// Past the last row at or before this position.
    private func end(_ time: Int, _ sequence: Int) -> Int {
        var low = 0, high = rows.count
        while low < high {
            let middle = (low + high) / 2, row = rows[middle]
            if row.time > time || (row.time == time && row.sequence > sequence) { high = middle } else { low = middle + 1 }
        }
        return low
    }

    private mutating func insert(_ row: Row) { rows.insert(row, at: end(row.time, row.sequence)) }

    /// History arrives in another order, and a reconnect is not news.
    public mutating func pause() { isLive = false }

    /// The member stops watching, so what comes next is new to them.
    public mutating func lookAway() {
        if away.isEmpty { away = cursor == "0-0" ? head : cursor }
    }

    /// The member has the latest in view.
    public mutating func catchUp() {
        if isCurrent { away = "" }
    }

    public mutating func unmark() { (away, mark) = ("", nil) }

    public mutating func endPass() { passUntil = 0 }

    public mutating func apply(_ page: ChatPage, for action: ChatAction, at local: Int, isAway: Bool = false) -> Change {
        var change = Change()
        let marked = mark
        offset = page.now - local
        active = page.active
        passUntil = page.passUntil
        if page.isReset {
            for row in rows where !row.isNews { change.removed.insert(row.id) }
            rows.removeAll { !$0.isNews }
            (cursor, older, away, mark, isLive) = ("", "", "", nil, false)
        }
        let isInitial = cursor.isEmpty
        if isAway, !isInitial { lookAway() }
        if action == .older {
            older = page.more ? page.cursor : ""
        } else if isInitial {
            cursor = page.first
            head = page.lines.first?.id ?? "0-0"
            older = page.more ? page.cursor : ""
        } else {
            cursor = page.cursor
        }
        revision = page.revision
        vote = page.vote
        avatars.merge(page.avatars) { $1 }
        if let names = page.muted, muted != Set(names) {
            muted = Set(names)
            change.isRearranged = true
        }
        if let news = page.news { announce(news, &change) }
        for line in page.lines {
            let known = index(of: line.id), (time, sequence) = Self.position(line.id)
            if line.isRemoved {
                if let known, rows[known].isRemoved { continue }
                forget(&change) { $0 == line.id }
                let row = Row(id: line.id, time: time, sequence: sequence, name: "", text: "")
                if let known {
                    rows[known] = row
                    change.removed.insert(line.id)
                    change.updated.insert(line.id)
                    change.fresh.remove(line.id)
                } else if !line.isChange {
                    insert(row)
                    change.added.insert(line.id)
                }
            } else if line.name.isEmpty {
                if known != nil { remove(line.id, &change) }
            } else if let known {
                guard rows[known].counts != line.counts || rows[known].mine != line.mine else { continue }
                rows[known].counts = line.counts
                rows[known].mine = line.mine
                change.updated.insert(line.id)
            } else if !line.isChange {
                insert(Row(id: line.id, time: time, sequence: sequence, name: line.name, text: line.text, counts: line.counts, mine: line.mine, refs: line.refs))
                change.added.insert(line.id)
                if action != .older, isLive, time > page.now - 6000 { change.fresh.insert(line.id) }
            }
        }
        if action != .older {
            isLive = isInitial || !page.more
            isCurrent = isInitial || !page.more
        }
        trim(page.oldest, &change)
        expire(at: page.now)
        if case .send = action { unmark() } else if !away.isEmpty, !page.lines.isEmpty || page.muted != nil { findMark() }
        if let mark, self[mark].map({ $0.isRemoved || muted.contains($0.name) }) ?? true { self.mark = nil }
        if mark != marked { change.isRearranged = true }
        // A new start brings back most of what it took.
        if page.isReset { change.removed.subtract(change.added) }
        change.updated.subtract(change.added)
        return change
    }

    private mutating func findMark() {
        mark = nil
        for row in rows.reversed() where !row.isNews {
            guard Self.isEarlier(away, than: row.id) else { break }
            if !row.isRemoved, !muted.contains(row.name), row.name != me { mark = row.id }
        }
    }

    private mutating func announce(_ news: [ChatPage.News], _ change: inout Change) {
        let present = Dictionary(news.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        rows.removeAll { row in
            guard row.isNews, present[row.id]?.title != row.text else { return false }
            change.removed.insert(row.id)
            return true
        }
        let known = Set(rows.lazy.filter(\.isNews).map(\.id))
        for story in news where !known.contains(story.path) && !change.added.contains(story.path) {
            insert(Row(id: story.path, time: story.time, sequence: 0, name: "", text: story.title))
            change.removed.remove(story.path)
            change.added.insert(story.path)
        }
    }

    private mutating func remove(_ id: String, _ change: inout Change) {
        guard let n = index(of: id) else { return }
        rows.remove(at: n)
        if change.added.remove(id) == nil { change.removed.insert(id) }
        change.updated.remove(id)
        change.fresh.remove(id)
        forget(&change) { $0 == id }
    }

    /// Mentions stop pointing at messages that are gone.
    private mutating func forget(_ change: inout Change, _ isGone: (String) -> Bool) {
        for n in rows.indices where !rows[n].refs.isEmpty {
            let refs = rows[n].refs.filter { !isGone($0.value) }
            guard refs.count < rows[n].refs.count else { continue }
            rows[n].refs = refs
            change.updated.insert(rows[n].id)
        }
    }

    public mutating func forget(_ id: String) -> Change {
        var change = Change()
        forget(&change) { $0 == id }
        return change
    }

    /// Drops what the room itself no longer has.
    private mutating func trim(_ bound: String, _ change: inout Change) {
        guard bound != oldest else { return }
        oldest = bound
        if bound.isEmpty || !older.isEmpty && !Self.isEarlier(bound, than: older) { older = "" }
        let isGone: (String) -> Bool = { bound.isEmpty || Self.isEarlier($0, than: bound) }
        rows.removeAll { row in
            guard !row.isNews, isGone(row.id) else { return false }
            if change.added.remove(row.id) == nil { change.removed.insert(row.id) }
            change.fresh.remove(row.id)
            return true
        }
        forget(&change, isGone)
    }

    /// Takes down a vote that is over.
    public mutating func expire(at now: Int) {
        if let vote, vote.ends <= now { self.vote = nil }
    }

    /// Who spoke in the last ten minutes, latest first, for the names that complete `prefix`.
    public func speakers(_ prefix: String, except me: String, at now: Int) -> [Row] {
        var names: Set = [me], result: [Row] = []
        for row in rows.reversed() {
            guard row.time > now - Self.recent, result.count < 5 else { break }
            if !row.name.isEmpty, !muted.contains(row.name), row.name.hasPrefix(prefix), names.insert(row.name).inserted { result.append(row) }
        }
        return result
    }
    public static let recent = 600_000
}

/// What the member is writing, with the messages its mentions answer.
public struct ChatDraft: Sendable {
    private struct Binding { var at: Int; let name, id: String }

    public private(set) var text = ""
    private var bindings: [Binding] = []
    /// How many characters a message has before it costs streetcred.
    public var included = ChatTerms().included
    /// Lets a paid message whose answer got lost be sent again without paying twice.
    private var receipt: (text: String, nonce: String)?

    public init() {}

    /// Follows the picked mentions through an edit. Changing one detaches it, even if the same name is typed again.
    public mutating func edit(_ new: String) {
        defer { text = new }
        guard !bindings.isEmpty, new != text else { return }
        let old = Array(text.utf16), now = Array(new.utf16), delta = now.count - old.count
        var left = 0, right = old.count
        while left < right, left < now.count, now[left] == old[left] { left += 1 }
        while right > left, right + delta > left, now[right + delta - 1] == old[right - 1] { right -= 1 }
        bindings = bindings.compactMap { binding in
            var binding = binding
            let length = binding.name.utf16.count + 1
            if binding.at >= right { binding.at += delta } else if binding.at + length > left { return nil }
            let end = binding.at + length
            guard binding.at >= 0, end <= now.count, String(decoding: now[binding.at..<end], as: UTF16.self) == "@" + binding.name else { return nil }
            if end < now.count, let next = String(decoding: now[end..<min(end + 2, now.count)], as: UTF16.self).unicodeScalars.first, ChatText.isWord(next) { return nil }
            return binding
        }
    }

    /// Where the name being typed after an `@` starts, and what there is of it.
    public static func prefix(in text: String, at caret: Int) -> (start: Int, name: String)? {
        let ns = text as NSString
        guard caret <= ns.length, case let before = ns.substring(to: caret),
              let match = before.firstMatch(of: /(?:^|[\s(\[{,;:!?])(@[A-Za-z0-9_]{0,16})$/) else { return nil }
        if caret < ns.length, let next = Unicode.Scalar(ns.character(at: caret)), next.isASCII, ChatText.isWord(next) { return nil }
        guard before.utf8.count(where: { $0 == 0x60 }).isMultiple(of: 2), before.firstMatch(of: /(?:^|\s)https?:\/\/\S*$/.ignoresCase()) == nil else { return nil }
        return (caret - match.1.utf16.count, match.1.dropFirst().lowercased())
    }

    /// Writes a mention that answers `id`. Tells where the caret goes, or nil when there is no room.
    public mutating func mention(_ name: String, _ id: String, replacing range: NSRange) -> Int? {
        let ns = text as NSString, marks = "([{,;:!?"
        func isSpace(_ at: Int) -> Bool { Unicode.Scalar(ns.character(at: at))?.properties.isWhitespace ?? false }
        func isMark(_ at: Int, _ set: String) -> Bool { Unicode.Scalar(ns.character(at: at)).map(set.unicodeScalars.contains) ?? false }
        let pad = range.location > 0 && !isSpace(range.location - 1) && !isMark(range.location - 1, marks) ? " " : ""
        let end = NSMaxRange(range), gap = end < ns.length && (isSpace(end) || isMark(end, ".,;:!?)")) ? "" : " "
        let value = pad + "@" + name + gap, result = ns.replacingCharacters(in: range, with: value)
        guard result.unicodeScalars.count <= ChatText.limit else { return nil }
        let delta = result.utf16.count - ns.length
        bindings = bindings.compactMap { binding in
            var binding = binding
            if binding.at >= end { binding.at += delta } else if binding.at + binding.name.utf16.count + 1 > range.location { return nil }
            return binding
        }
        text = result
        let at = range.location + pad.utf16.count
        bindings.removeAll { $0.at == at }
        bindings.append(Binding(at: at, name: name, id: id))
        return range.location + value.utf16.count
    }

    public mutating func forget(_ ids: Set<String>) { bindings.removeAll { ids.contains($0.id) } }
    /// Text that was sent and later written again is a new message, with a price of its own.
    public mutating func confirm(_ sent: String) { if receipt?.text == sent { receipt = nil } }
    public mutating func clear() { (text, bindings, receipt) = ("", [], nil) }

    /// The picked mentions, as the server names them.
    public var refs: String {
        guard !bindings.isEmpty else { return "" }
        var ordinals: [String: Int] = [:], result: [String] = []
        for mention in ChatText.mentions(in: text) {
            let n = ordinals[mention.name, default: 0]
            ordinals[mention.name] = n + 1
            if let binding = bindings.first(where: { $0.at == mention.range.location && $0.name == mention.name }) { result.append("\(binding.name).\(n)=\(binding.id)") }
        }
        return result.prefix(8).joined(separator: ",")
    }

    public mutating func action() -> ChatAction {
        guard ChatText.isLong(text, included: included) else { return .send(text: text, refs: refs, nonce: nil) }
        if receipt?.text != text { receipt = (text, UUID().uuidString.replacing("-", with: "").lowercased()) }
        return .send(text: text, refs: refs, nonce: receipt?.nonce)
    }
}

/// The whole room as the text file the site saves.
public struct ChatTranscript: Sendable {
    private var lines: [(id: String?, name: String, time: Int, prefix: String, text: String)] = []
    private var oldest = ""
    private var muted: Set<String> = []

    public init() {}

    public mutating func add(_ page: ChatPage, news: Bool) {
        oldest = page.oldest
        if let names = page.muted { muted = Set(names) }
        if news, let stories = page.news {
            lines.removeAll { $0.id == nil }
            for story in stories { lines.append((nil, "", story.time, "*** Home: ", story.title + " · " + MZClient.site.absoluteString + story.path)) }
        }
        // Later pages also tell what has changed or gone since.
        let gone = Set(page.lines.lazy.filter(\.name.isEmpty).map(\.id))
        if !gone.isEmpty { lines.removeAll { $0.id.map(gone.contains) ?? false } }
        for line in page.lines where !line.name.isEmpty && !line.isChange { lines.append((line.id, line.name, ChatLog.position(line.id).time, "<\(line.name)> ", line.text)) }
    }

    public func text(in zone: TimeZone = .current) -> String {
        let clock = Date.VerbatimFormatStyle(format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)", timeZone: zone, calendar: Calendar(identifier: .gregorian))
        let start = ChatLog.position(oldest).time
        // Pages come newest first, and so do the messages of the same moment.
        return lines.enumerated().sorted { ($0.element.time, $1.offset) < ($1.element.time, $0.offset) }.map(\.element).filter { line in
            line.id.map { !oldest.isEmpty && !ChatLog.isEarlier($0, than: oldest) && !muted.contains(line.name) } ?? (line.time >= start)
        }.flatMap { line in
            let time = Date(timeIntervalSince1970: Double(line.time) / 1000).formatted(clock)
            return line.text.split(separator: "\n", omittingEmptySubsequences: false).map { part in
                "[\(time)] \(line.prefix)" + String(String.UnicodeScalarView(part.unicodeScalars.map { $0.value < 0x20 || [0x7f, 0x85, 0x2028, 0x2029].contains($0.value) ? " " : $0 })) + "\n"
            }
        }.joined()
    }

    public static func name(_ date: Date) -> String {
        "macchinazero-home-" + date.formatted(.iso8601.year().month().day().dateSeparator(.dash)) + "T" + date.formatted(.iso8601.time(includingFractionalSeconds: false).timeSeparator(.omitted)).prefix(4) + ".txt"
    }
}
