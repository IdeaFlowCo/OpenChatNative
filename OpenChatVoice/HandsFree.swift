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
    /// Also the message id, so the server collapses a repeat into one message.
    let id: String
    let accountID: String
    let conversationID: String
    /// The name the person heard before saying yes.
    let label: String
    let text: String
    let approvedAt: Date
    let expiresAt: Date

    init(id: String = UUID().uuidString.lowercased(), accountID: String, conversationID: String, label: String, text: String, approvedAt: Date) {
        self.id = id; self.accountID = accountID; self.conversationID = conversationID
        self.label = label; self.text = text; self.approvedAt = approvedAt
        expiresAt = approvedAt + HandsFree.lifetime
    }

    var words: String { Self.digest([accountID, conversationID, text]) }
    var digest: String { Self.digest([id, words, label, "\(approvedAt.timeIntervalSince1970)", "\(expiresAt.timeIntervalSince1970)"]) }
    private static func digest(_ parts: [String]) -> String {
        SHA256.hash(data: Data(parts.map { "\($0.utf8.count):\($0)" }.joined().utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

enum ApprovalOutcome: Codable, Equatable, Sendable {
    case sent
    case notSent(VoiceFailure)
    case unknown

    func spoken(_ label: String) -> String {
        switch self {
        case .sent: "Sent to \(label)."
        case .notSent(.expired): "Your message to \(label) ran out of time before your iPhone could send it. Nothing was sent."
        case let .notSent(failure): "Your message to \(label): \(failure.spoken)"
        case .unknown: "I can't tell whether your message to \(label) arrived. Check OpenChat before sending it again."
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
actor HandsFreeStore {
    struct Waiting: Codable, Equatable, Sendable {
        let id: String
        let words: String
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
        all.append(Waiting(id: approval.id, words: approval.words, label: approval.label, expiresAt: approval.expiresAt))
        do { try write(all, to: queueFile, unlockedOnly: false) } catch { throw VoiceFailure.storage }
    }
    func drop(_ id: String) { try? write(queue().filter { $0.id != id }, to: queueFile, unlockedOnly: false) }

    /// False for a result that is already known, or that this Watch never asked for.
    @discardableResult func finish(_ result: ApprovalResult) -> Bool {
        guard var all = try? queue(), let index = all.firstIndex(where: { $0.id == result.id }), all[index].outcome == nil else { return false }
        all[index].outcome = result.outcome
        try? write(all, to: queueFile, unlockedOnly: false)
        return true
    }

    /// The same words to the same person with no answer yet.
    func unanswered(_ approval: Approval) -> Waiting? {
        (try? queue())?.last { $0.words == approval.words && $0.outcome == nil }
    }

    func status(now: Date) -> String? {
        guard let last = (try? queue())?.last, now.timeIntervalSince(last.expiresAt) < 86_400 else { return nil }
        if let outcome = last.outcome { return outcome.spoken(last.label) }
        return now < last.expiresAt ? Self.queued(last.label) : Self.noAnswer(last.label)
    }
    static func queued(_ label: String) -> String { "Queued on your iPhone for \(label). It isn't sent yet." }
    static func noAnswer(_ label: String) -> String { "Your iPhone hasn't answered about your message to \(label). Check OpenChat before sending it again." }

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
