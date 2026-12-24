import AVFoundation
import MZCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Keeps Home chat in step with the site. One request at a time carries reading, history and what the member does, like the site's script.
final class ChatRoom {
    private(set) var log = ChatLog()
    private(set) var isClosed = false
    /// Whether the member would miss what arrives now.
    var isAway: () -> Bool = { false }
    var changed: (ChatLog.Change, ChatAction) -> Void = { _, _ in }
    /// The action went through, or did not and why.
    var finished: (ChatAction, String?) -> Void = { _, _ in }
    var closed: (ChatError) -> Void = { _ in }
    var reopened: () -> Void = {}
    /// Someone else is reading now, or nobody.
    var left: () -> Void = {}
    /// Whether the reader is close enough to the top for the page above.
    var wantsOlder: () -> Bool = { false }
    /// Whether that page should follow without the usual wait.
    var needsOlder: () -> Bool = { false }

    private let client = MZClient()
    /// What was asked for as one member must never go out as another.
    private let epoch = Session.shared.epoch
    private var actions: [ChatAction] = []
    private var timer: Task<Void, Never>?
    private var isBusy = false
    /// A long climb through history must not hold up what is being said.
    private var lastRead = 0
    private(set) var isRunning = false
    private(set) var isOffline = false
    /// Answers to what was asked before the room closed no longer count.
    private var visit = 0
    private var knowsPass = false

    static var now: Int { Int(Date().timeIntervalSince1970 * 1000) }
    var now: Int { Self.now + log.offset }

    isolated deinit { timer?.cancel() }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        schedule(0)
    }

    func pause() {
        isRunning = false
        timer?.cancel()
        log.pause()
    }

    func expire() { log.expire(at: now) }
    func greet(_ name: String) { log.me = name }
    func lookAway() { log.lookAway() }
    func catchUp() { log.catchUp() }
    func unmark() { log.unmark() }

    /// When the pass ends, once the site has said.
    var passUntil: Int? { knowsPass ? log.passUntil : nil }

    func forget(_ id: String) {
        let change = log.forget(id)
        if !change.isEmpty { changed(change, .read) }
    }

    func send(_ action: ChatAction) -> Bool {
        guard !isClosed, actions.count < 8 else { return false }
        actions.append(action)
        sync()
        return true
    }

    func schedule(_ delay: TimeInterval = 2) {
        timer?.cancel()
        guard !isClosed, isRunning else { return }
        timer = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            if !Task.isCancelled { self?.sync() }
        }
    }

    /// Asks for the page above right away, unless something is under way or the last attempt failed.
    func hurry() {
        if isRunning, !isBusy, !isOffline { sync() }
    }

    private func csrf() async -> String? {
        if case .pending = Session.shared.state { await Session.shared.refresh() }
        guard epoch == Session.shared.epoch, case .member(let account) = Session.shared.state else { return nil }
        return account.csrf
    }

    private func sync() {
        guard !isBusy, !isClosed, isRunning || !actions.isEmpty else { return }
        isBusy = true
        let next = actions.isEmpty ? nil : actions.removeFirst(), isBack = next == nil && !log.older.isEmpty && Self.now - lastRead < 2000 && (wantsOlder() || needsOlder())
        let action = next ?? (isBack ? .older : .read), hadCursor = !log.cursor.isEmpty, visit = visit
        if !isBack { lastRead = Self.now }
        Task {
            var delay: TimeInterval = 2
            do {
                guard let csrf = await csrf() else { throw URLError(.userAuthenticationRequired) }
                let page = try await client.chat(action, cursor: isBack ? log.older : log.cursor, revision: log.revision, csrf: csrf)
                guard epoch == Session.shared.epoch else { return leave() }
                guard visit == self.visit else { return resume() }
                knowsPass = true
                let change = log.apply(page, for: action, at: Self.now, isAway: isAway())
                // An answer that comes after the reader left must not make the room live again.
                if !isRunning { log.pause() }
                if let balance = page.balance { Session.shared.update(balance: balance) }
                changed(change, action)
                if next != nil || isOffline { finished(action, nil) }
                isOffline = false
                if !log.older.isEmpty && (needsOlder() || wantsOlder()) || hadCursor && !isBack && page.more { delay = 0.08 }
            } catch {
                guard epoch == Session.shared.epoch else { return leave() }
                guard visit == self.visit else { return resume() }
                delay = 5
                if let error = error as? ChatError, error.isFinal { close(error) }
                if let error = error as? ChatError, error.isExpired {
                    log.endPass()
                    knowsPass = true
                }
                let isUnsure = if case .join = action { !(error is ChatError) } else { false }
                if next == nil || isUnsure { log.pause() }
                // The notice of a paid message stays until it is sent again.
                let isPaid = if case .send(_, _, _?) = action { true } else { false }
                if next == nil || !(error is ChatError) && !isPaid { isOffline = true }
                finished(action, Self.notice(error, action))
            }
            isBusy = false
            if actions.isEmpty { schedule(delay) } else { sync() }
        }
    }

    private func resume() {
        isBusy = false
        if actions.isEmpty { schedule(0) } else { sync() }
    }

    private func leave() {
        isClosed = true
        isBusy = false
        actions = []
        timer?.cancel()
        left()
    }

    static let interrupted = "Connection interrupted. Reconnecting…"
    static let unconfirmed = "No confirmation received. Retry this unchanged draft here within an hour to avoid a second charge."

    private static func notice(_ error: any Error, _ action: ChatAction) -> String {
        if let error = error as? ChatError { return error.isExpired ? "Your chat pass expired. Join again to participate." : error.notice }
        if case .join = action { return "No confirmation received. Checking your chat pass…" }
        if case .send(_, _, _?) = action { return unconfirmed }
        return interrupted
    }

    private func close(_ error: ChatError) {
        isClosed = true
        actions = []
        timer?.cancel()
        log = ChatLog()
        (visit, knowsPass, isOffline) = (visit + 1, false, false)
        closed(error)
        guard error.status == 403, let wait = error.wait, 1...3600 ~= wait else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            self?.reopen()
        }
    }

    func reopen() {
        guard isClosed else { return }
        isClosed = false
        reopened()
        schedule(0)
    }

    func profile(_ name: String) async throws -> ChatProfile {
        guard let csrf = await csrf() else { throw URLError(.userAuthenticationRequired) }
        do { return try await client.chatProfile(name, csrf: csrf) } catch let error as ChatError {
            if error.isFinal, !isClosed, epoch == Session.shared.epoch { close(error) }
            throw error
        }
    }

    /// The whole room as text, read afresh so it leaves out what has been removed.
    func transcript(news: Bool) async throws -> String {
        guard let csrf = await csrf() else { throw URLError(.userAuthenticationRequired) }
        var transcript = ChatTranscript(), page = try await client.chat(.read, cursor: "", revision: "", csrf: csrf)
        transcript.add(page, news: news)
        while page.more {
            page = try await client.chat(.older, cursor: page.cursor, revision: page.revision, csrf: csrf)
            transcript.add(page, news: news)
        }
        return await Self.write(transcript)
    }

    @concurrent nonisolated private static func write(_ transcript: ChatTranscript) async -> String { transcript.text() }
}

/// The site's soft bell for a mention: 880 Hz, gone in a quarter of a second.
@concurrent nonisolated private func bell() async -> AVAudioPlayer? {
    let rate = 44100, count = rate * 27 / 100
    var wave = Data("RIFF".utf8)
    func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { wave.append(contentsOf: $0) } }
    add(UInt32(36 + count * 2))
    wave.append(contentsOf: "WAVEfmt ".utf8)
    add(UInt32(16)); add(UInt16(1)); add(UInt16(1)); add(UInt32(rate)); add(UInt32(rate * 2)); add(UInt16(2)); add(UInt16(16))
    wave.append(contentsOf: "data".utf8)
    add(UInt32(count * 2))
    for n in 0..<count {
        let t = Double(n) / Double(rate), gain = t < 0.009 ? 0.055 * t / 0.009 : 0.055 * pow(0.0001 / 0.055, min(1, (t - 0.009) / 0.251))
        add(Int16(sin(2 * .pi * 880 * t) * gain * 32767))
    }
    // Respects the silent switch and leaves other audio alone.
    #if os(iOS)
    try? AVAudioSession.sharedInstance().setCategory(.ambient)
    #endif
    let player = try? AVAudioPlayer(data: wave)
    player?.prepareToPlay()
    return player
}

final class Chime {
    private var player: AVAudioPlayer?

    func ring() {
        Task {
            if player == nil { player = await bell() }
            player?.currentTime = 0
            player?.play()
        }
    }
}

/// Whether anyone is talking on Home, for the dot on the header's icon.
enum ChatPulse {
    static var isActive = false
}
