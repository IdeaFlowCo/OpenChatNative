import CryptoKit
import Foundation

/// Which sends are unsettled. Survives a relaunch. Holds a digest of the words, never the words.
///
/// An id is reserved before anything leaves the device. It is given up only when its one and only attempt
/// certainly never arrived. After any attempt with an unknown outcome the id stays, with no time limit, until
/// OpenChat shows the message or accepts the id, or the person clears it. Until then the same words to the same person mean the same message.
actor VoiceMemory {
    struct Attempt: Codable, Equatable {
        let id: String; let key: String; let at: Date
        /// Real tries, and promises that repeating the words is safe. An answer to an older number never clears the id.
        /// Missing in files written before 0.5.0.
        var tries: Int?
        var conversationID: String?
        /// Real tries only. Missing before 0.5.7.
        var sends: Int?
        /// A hands-free yes that the iPhone may still act on until then.
        var waitingUntil: Date?
        /// OpenChat has it. The id stays only to keep a promise, and is not a doubt.
        var delivered: Bool?

        var realTries: Int { sends ?? tries ?? 1 }
        var hasArrived: Bool { delivered ?? false }
        /// Handed to the iPhone once and not answered yet. Not sent, as far as this device knows, and no doubt.
        func isWaiting(_ now: Date) -> Bool { realTries == 1 && (waitingUntil ?? .distantPast) > now }
    }
    struct Heard: Codable, Equatable { let accountID: String; let conversationIDs: [String]; let at: Date }
    private struct State: Codable { var attempts: [Attempt] = []; var heard: Heard? }

    /// Nothing unsettled is ever dropped to make room. When this many are waiting, no new words are tried.
    static let most = 200
    /// How long “reply” remembers what was just read out.
    static let window: TimeInterval = 600
    private let url: URL
    private var loaded: State?

    init(url: URL) { self.url = url }

    static func standard() -> VoiceMemory {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return VoiceMemory(url: folder.appendingPathComponent("openchat-voice.json"))
    }

    /// The same unsettled words get their original id back, however old it is.
    func reserve(accountID: String, conversationID: String, text: String, now: Date, waitingUntil: Date? = nil) throws -> (id: String, tries: Int) {
        var state = try load()
        let key = Self.key(accountID, conversationID, text), before = state
        if let index = state.attempts.firstIndex(where: { $0.key == key }) {
            state.attempts[index].sends = state.attempts[index].realTries + 1
            state.attempts[index].tries = (state.attempts[index].tries ?? 1) + 1
        } else {
            guard state.attempts.count < Self.most else { throw VoiceFailure.tooManyUnsettled }
            state.attempts.append(Attempt(id: UUID().uuidString.lowercased(), key: key, at: now, tries: 1, conversationID: conversationID, sends: 1, waitingUntil: waitingUntil))
        }
        do { try save(state) } catch { loaded = before; throw VoiceFailure.storage }
        let attempt = state.attempts.first { $0.key == key }!
        return (attempt.id, attempt.tries ?? 1)
    }

    /// OpenChat has the message, says the try numbered `answered`. The same words are a new message from now on, unless
    /// there was a later try or promise: then the id stays, and the next repeat finds the message and settles it.
    /// It is no longer a doubt: every try has the same id, so there is one copy.
    func settle(_ id: String, tries answered: Int) {
        guard var state = try? load(), let index = state.attempts.firstIndex(where: { $0.id == id }) else { return }
        if state.attempts[index].tries ?? 1 == answered { state.attempts.remove(at: index) } else { state.attempts[index].delivered = true }
        try? save(state)
    }
    /// The person has seen that it was sent, so the same words are a new message from now on.
    func sawDelivered(_ id: String) { forget { $0.id == id && $0.hasArrived } }

    /// Call before telling the person that repeating the words is safe. An answer to an earlier try can then no longer
    /// clear the id. False if OpenChat already has the message.
    func promise(_ id: String) -> Bool {
        sawDelivered(id)
        return promise { $0.id == id }
    }
    func promise(accountID: String, conversationID: String, text: String) -> Bool {
        let key = Self.key(accountID, conversationID, text)
        return promise { $0.key == key }
    }
    enum Standing { case settled, waiting, doubtful }
    /// What can be said about everything still on record. No age limit. An unreadable record counts as a doubt.
    func standing(now: Date) -> Standing {
        guard let open = (try? load())?.attempts.filter({ !$0.hasArrived }) else { return .doubtful }
        if open.isEmpty { return .settled }
        return open.allSatisfy { $0.isWaiting(now) } ? .waiting : .doubtful
    }
    /// For failures that happen before the words are looked at.
    func promiseAll(now: Date) -> Standing {
        let standing = standing(now: now)
        _ = promise { !$0.hasArrived }
        return standing
    }
    private func promise(_ match: (Attempt) -> Bool) -> Bool {
        guard var state = try? load() else { return true }
        let found = state.attempts.indices.filter { match(state.attempts[$0]) }
        for index in found { state.attempts[index].tries = (state.attempts[index].tries ?? 1) + 1 }
        if !found.isEmpty { try? save(state) }
        return !found.isEmpty
    }

    /// One try at a time for the same words to the same person. A second one waits and gets the first one's result.
    private var running: [String: Task<VoiceMessenger.Delivery, Error>] = [:]
    func alone(accountID: String, conversationID: String, text: String,
               _ send: @escaping @Sendable () async throws -> VoiceMessenger.Delivery) async throws -> VoiceMessenger.Delivery {
        let key = Self.key(accountID, conversationID, text)
        if let first = running[key] { return try await first.value }
        let task = Task { try await send() }
        running[key] = task
        defer { running[key] = nil; tried() }
        return try await task.value
    }
    /// Called after every try, however it ended and wherever it began, so that a screen can show a new doubt at once.
    private var tried: @Sendable () -> Void = {}
    func afterEveryTry(_ call: @escaping @Sendable () -> Void) { tried = call }

    /// This attempt certainly did not arrive. True if that settles the id, false if another attempt is still unknown.
    /// A promise does not count: with no copy in OpenChat, a repeat under a new id is the only one.
    func giveUp(_ id: String) -> Bool {
        guard let attempt = (try? load())?.attempts.first(where: { $0.id == id }), attempt.realTries == 1, !attempt.hasArrived else { return false }
        forget { $0.id == id }
        return true
    }

    /// How often the words with this unsettled id have really been tried. Nil once OpenChat has them.
    func sends(_ id: String) throws -> Int? { try load().attempts.first { $0.id == id && !$0.hasArrived }?.realTries }

    func isUnsettled(accountID: String, conversationID: String, text: String) -> Bool {
        unsettledID(accountID: accountID, conversationID: conversationID, text: text) != nil
    }
    func unsettledID(accountID: String, conversationID: String, text: String) -> String? {
        let key = Self.key(accountID, conversationID, text)
        return (try? load())?.attempts.first { $0.key == key && !$0.hasArrived }?.id
    }
    func hasUnsettled() -> Bool { (try? load()).map { !$0.attempts.allSatisfy(\.hasArrived) } ?? true }
    /// The doubts to show. A first try that is still running is not one yet.
    func unsettled() -> [Attempt] {
        ((try? load())?.attempts ?? []).filter { !$0.hasArrived && (running[$0.key] == nil || $0.realTries > 1) }
    }
    /// The person looked in OpenChat and wants the same words to count as new.
    func dismiss(_ ids: [String]) { forget { ids.contains($0.id) && running[$0.key] == nil } }

    private func forget(_ match: (Attempt) -> Bool) {
        guard var state = try? load() else { return }
        state.attempts.removeAll(where: match)
        try? save(state)
    }

    func remember(_ heard: Heard?) {
        guard var state = try? load() else { return }
        state.heard = heard
        try? save(state)
    }

    func heard(accountID: String, now: Date) -> [String] {
        guard let heard = (try? load())?.heard, heard.accountID == accountID,
              now.timeIntervalSince(heard.at) <= Self.window else { return [] }
        return heard.conversationIDs
    }

    /// An unreadable file is an error. Treating it as empty would forget an unsettled send and could deliver it twice.
    private func load() throws -> State {
        if let loaded { return loaded }
        guard FileManager.default.fileExists(atPath: url.path) else { return State() }
        do { loaded = try JSONDecoder().decode(State.self, from: Data(contentsOf: url)) } catch { throw VoiceFailure.storage }
        return loaded!
    }
    private func save(_ state: State) throws {
        loaded = state
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var options: Data.WritingOptions = [.atomic]
        #if !os(macOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try JSONEncoder().encode(state).write(to: url, options: options)
    }

    static func key(_ accountID: String, _ conversationID: String, _ text: String) -> String {
        let joined = [accountID, conversationID, text].map { "\($0.utf8.count):\($0)" }.joined()
        return SHA256.hash(data: Data(joined.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
