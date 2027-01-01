import CryptoKit
import Foundation

/// Hands-free sending from the Watch. The Watch queues words the person has approved out loud. The iPhone,
/// which holds the only credentials, checks the approval and sends it once. Off unless turned on in the iPhone app.
enum HandsFree {
    static let switchKey = "voice.handsFreeWatch"
    static func allowedKey(_ accountID: String) -> String { "voice.handsFreeAllowed.\(accountID)" }
    /// How long a yes lasts.
    static let lifetime: TimeInterval = 300
    /// A send must be able to finish before the yes runs out, so none starts later than this before expiry.
    static let sendTime: TimeInterval = 10

    static let namesField = "handsFreeNames", approvalField = "approval", resultField = "result"
}

/// The people the owner has allowed, as the iPhone last knew them. This is all the Watch keeps.
struct HandsFreeNames: Codable, Equatable, Sendable {
    let on: Bool
    let directory: VoiceDirectory
    /// Worked out against every conversation, so a shared name is told apart even if only one of them is allowed.
    let labels: [String: String]

    static let off = HandsFreeNames(on: false, directory: VoiceDirectory(accountID: "", accountName: "", recipients: []), labels: [:])

    /// Groups are left out: their members can change between the yes and the send.
    static func offered(_ all: VoiceDirectory) -> [VoiceRecipient] { all.recipients.filter { !$0.isGroup && $0.canPost } }

    init(on: Bool, directory: VoiceDirectory, labels: [String: String]) { self.on = on; self.directory = directory; self.labels = labels }
    init(allowed: Set<String>, from all: VoiceDirectory) {
        let people = Self.offered(all).filter { allowed.contains($0.id) }.prefix(50)
        self.init(on: true, directory: VoiceDirectory(accountID: all.accountID, accountName: all.accountName, recipients: Array(people)),
                  labels: Dictionary(uniqueKeysWithValues: people.map { ($0.id, all.label($0)) }))
    }
    func label(_ person: VoiceRecipient) -> String { labels[person.id] ?? directory.label(person) }
}

/// One yes, for one person and one set of words, usable once and only for a short time.
struct Approval: Codable, Equatable, Sendable {
    /// Usable once.
    let id: String
    /// The server collapses repeats of this into one message. It outlives the approval: see VoiceMemory.
    var messageID: String
    /// Which try with this message id this is. After the first, an earlier one may have arrived.
    var tries: Int
    var isRepeat: Bool { tries > 1 }
    let accountID: String
    let conversationID: String
    /// The name the person heard before saying yes.
    let label: String
    let text: String
    let approvedAt: Date
    let expiresAt: Date

    init(id: String = UUID().uuidString.lowercased(), messageID: String? = nil, tries: Int = 1, accountID: String, conversationID: String, label: String, text: String, approvedAt: Date) {
        self.id = id; self.messageID = messageID ?? id; self.tries = tries; self.accountID = accountID; self.conversationID = conversationID
        self.label = label; self.text = text; self.approvedAt = approvedAt
        expiresAt = approvedAt + HandsFree.lifetime
    }

    var digest: String { Self.digest([id, messageID, "\(tries)", accountID, conversationID, text, label, "\(approvedAt.timeIntervalSince1970)", "\(expiresAt.timeIntervalSince1970)"]) }
    private static func digest(_ parts: [String]) -> String {
        SHA256.hash(data: Data(parts.map { "\($0.utf8.count):\($0)" }.joined().utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

enum ApprovalOutcome: Codable, Equatable, Sendable {
    case sent
    /// Settled a message that may already have been there. There is one copy.
    case once
    /// The iPhone did not send it, and did not see it in OpenChat. The same words may still have gone out another way.
    case notSent(VoiceFailure)
    case unknown

    func spoken(_ label: String) -> String {
        switch self {
        case .sent: VoiceMessenger.Delivery.sent.spoken(label)
        case .once: VoiceMessenger.Delivery.once.spoken(label)
        case let .notSent(failure): "\(failure.reason) Your iPhone did not send your message to \(label). If you also sent it another way, check OpenChat before you send it again."
        case .unknown: "I can't tell whether your message to \(label) arrived. It may already have been sent. Check OpenChat before you send it again."
        }
    }
}

struct ApprovalResult: Codable, Equatable, Sendable {
    let id: String
    let label: String
    let outcome: ApprovalOutcome
    /// The same approval arrived again. Answer the Watch, but do not notify twice.
    var isRepeat = false
    var spoken: String { outcome.spoken(label) }
}

/// What the Watch remembers: the allowed names, and what it queued. Never the words.
/// Which message ids are still unsettled is VoiceMemory's job, shared with the ordinary actions.
actor HandsFreeStore {
    struct Waiting: Codable, Equatable, Sendable {
        let id: String
        var messageID: String? // Missing before 0.5.0, when it was always the approval's own id.
        var tries: Int?
        let label: String
        let expiresAt: Date
        var outcome: ApprovalOutcome?
    }
    private let folder: URL
    init(folder: URL) { self.folder = folder }
    static let shared = HandsFreeStore(folder: .applicationSupportDirectory)

    private var namesFile: URL { folder.appendingPathComponent("openchat-allowed.json") }
    private var queueFile: URL { folder.appendingPathComponent("openchat-queued.json") }

    // MARK: Names

    func save(_ names: HandsFreeNames) {
        guard names.on else { try? FileManager.default.removeItem(at: namesFile); return }
        try? write(names, to: namesFile, unlockedOnly: true)
    }
    func names() throws -> HandsFreeNames {
        guard let data = try? Data(contentsOf: namesFile), let names = try? JSONDecoder().decode(HandsFreeNames.self, from: data),
              names.on, !names.directory.recipients.isEmpty else { throw VoiceFailure.handsFreeOff }
        return names
    }

    // MARK: Queue

    func add(_ approval: Approval) throws {
        var all = try queue().filter { approval.approvedAt.timeIntervalSince($0.expiresAt) < 86_400 }
        all.append(Waiting(id: approval.id, messageID: approval.messageID, tries: approval.tries, label: approval.label, expiresAt: approval.expiresAt))
        do { try write(all, to: queueFile, unlockedOnly: false) } catch { throw VoiceFailure.storage }
    }
    func drop(_ id: String) { try? write(queue().filter { $0.id != id }, to: queueFile, unlockedOnly: false) }

    /// Gives the words their message id and writes both down. The approval that comes back is the one to queue.
    func queue(_ yes: Approval, _ memory: VoiceMemory) async throws -> Approval {
        var approval = yes
        (approval.messageID, approval.tries) = try await memory.reserve(
            accountID: yes.accountID, conversationID: yes.conversationID, text: yes.text, now: yes.approvedAt)
        do { try add(approval) } catch {
            _ = await memory.giveUp(approval.messageID)
            throw VoiceFailure.storage
        }
        return approval
    }

    /// Takes the iPhone's answer. False if it is already known, or this Watch never asked.
    @discardableResult
    func finish(_ result: ApprovalResult, _ memory: VoiceMemory) async -> Bool {
        guard let waiting = try? queue().first(where: { $0.id == result.id }), waiting.outcome == nil else { return false }
        let outcome = await believe(result.outcome, about: waiting, memory)
        guard var all = try? queue(), let index = all.firstIndex(where: { $0.id == result.id }), all[index].outcome == nil else { return false }
        all[index].outcome = outcome
        // Written first. If the app stops here, the message id stays unsettled, which can never make a second copy.
        do { try write(all, to: queueFile, unlockedOnly: false) } catch { return false }
        await memory.apply(outcome, to: waiting.messageID ?? waiting.id, tries: waiting.tries ?? 1)
        return true
    }

    /// The Watch also knows about its Send button, which shares the message id.
    private func believe(_ outcome: ApprovalOutcome, about waiting: Waiting, _ memory: VoiceMemory) async -> ApprovalOutcome {
        guard let messageID = waiting.messageID, outcome != .sent, outcome != .once else { return outcome }
        do {
            guard let tries = try await memory.tries(messageID) else { return .once } // Another try settled it.
            return tries > 1 ? .unknown : outcome
        } catch { return .unknown }
    }

    func status(now: Date, memory: VoiceMemory) async -> String? {
        guard let last = (try? queue())?.last, now.timeIntervalSince(last.expiresAt) < 86_400 else { return nil }
        if let outcome = last.outcome, outcome != .unknown { return outcome.spoken(last.label) }
        let known = await believe(.unknown, about: last, memory)
        if known == .once || last.outcome != nil { return known.spoken(last.label) }
        return now < last.expiresAt ? Self.queued(last.label) : Self.noAnswer(last.label)
    }
    private func onTheirWay(_ all: [Waiting], _ now: Date) -> [String] {
        all.filter { $0.outcome == nil && now < $0.expiresAt }.compactMap(\.messageID)
    }
    /// The doubts to show. A yes still on its way is not one yet: `status` says it isn't sent. Unless it was also tried another way.
    func doubts(now: Date, _ memory: VoiceMemory) async -> [VoiceMemory.Attempt] {
        let live = onTheirWay((try? queue()) ?? [], now)
        return await memory.unsettled().filter { ($0.tries ?? 1) > 1 || !live.contains($0.id) }
    }
    /// Clears what the person has checked, except words that a yes still on its way could send.
    func dismiss(_ ids: [String], now: Date, _ memory: VoiceMemory) async {
        guard let all = try? queue() else { return }
        let live = onTheirWay(all, now)
        let cleared = ids.filter { !live.contains($0) }
        // Forgotten here first, so a late answer cannot mistake a cleared id for a delivered one.
        do { try write(all.filter { !cleared.contains($0.messageID ?? $0.id) }, to: queueFile, unlockedOnly: false) } catch { return }
        await memory.dismiss(cleared)
    }
    static func queued(_ label: String) -> String { "Queued on your iPhone for \(label). It isn't sent yet." }
    /// For the moment after the yes. Later warnings reach the wrist only if this Watch may show them.
    static func queued(_ label: String, watchCanNotify: Bool) -> String {
        queued(label) + (watchCanNotify ? "" : " Notifications aren't allowed on this Watch, so open OpenChat later to check.")
    }
    static func noAnswer(_ label: String) -> String { "Your iPhone hasn't answered about your message to \(label). It may already have been sent. Check OpenChat before you send it again." }

    /// An unreadable file is an error, not an empty queue.
    private func queue() throws -> [Waiting] {
        guard FileManager.default.fileExists(atPath: queueFile.path) else { return [] }
        do { return try JSONDecoder().decode([Waiting].self, from: Data(contentsOf: queueFile)) } catch { throw VoiceFailure.storage }
    }
    private func write(_ value: some Encodable, to url: URL, unlockedOnly: Bool) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var options: Data.WritingOptions = [.atomic]
        #if !os(macOS)
        options.insert(unlockedOnly ? .completeFileProtection : .completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try JSONEncoder().encode(value).write(to: url, options: options)
    }
}

extension VoiceMemory {
    /// The answer to a queued approval, by the same rule as any other send. `tries` says which try it answers:
    /// after a later one, the person may have been told that repeating the words is safe, so the id must stay.
    func apply(_ outcome: ApprovalOutcome, to messageID: String, tries answered: Int) {
        switch outcome {
        case .sent, .once: settle(messageID, tries: answered)
        case .notSent: _ = giveUp(messageID)
        case .unknown: break
        }
    }
}
