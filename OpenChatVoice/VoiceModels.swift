import Foundation

/// One conversation a person can name out loud. `id` is the conversation id.
struct VoiceRecipient: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    /// Tells apart people who share a name. Email when known.
    let detail: String?
    let isGroup: Bool
    let unread: Int
    let canPost: Bool

    init(id: String, name: String, detail: String? = nil, isGroup: Bool = false, unread: Int = 0, canPost: Bool = true) {
        self.id = id; self.name = name; self.detail = detail
        self.isGroup = isGroup; self.unread = unread; self.canPost = canPost
    }
}

struct VoiceDirectory: Codable, Equatable, Sendable {
    let accountID: String
    let accountName: String
    let recipients: [VoiceRecipient]

    /// Everyone whose name is the same as this recipient's when said aloud, however it is spelled.
    func namesakes(of recipient: VoiceRecipient) -> [VoiceRecipient] {
        recipients.filter { SpokenName.sound($0.name) == SpokenName.sound(recipient.name) }
    }

    /// What to add when the name alone does not say who this is. Nil if it does.
    func distinction(_ recipient: VoiceRecipient) -> String? {
        let others = namesakes(of: recipient).filter { $0.id != recipient.id }
        guard !others.isEmpty else { return nil }
        let ending = "chat ending \(recipient.id.suffix(4))"
        guard let detail = recipient.detail else { return ending }
        return others.contains { $0.detail == detail } ? "\(detail), \(ending)" : detail
    }

    /// Everyone this recipient's name could mean when said aloud, including a longer name that starts with it.
    func soundalikes(of recipient: VoiceRecipient) -> [VoiceRecipient] { matches(recipient.name) }

    /// The name as spoken and shown. Adds a distinguishing detail only when two people share a name.
    func label(_ recipient: VoiceRecipient) -> String {
        distinction(recipient).map { "\(recipient.name) (\($0))" } ?? recipient.name
    }

    /// All plausible matches. Never picks one: more than one result means ask.
    func matches(_ spoken: String) -> [VoiceRecipient] {
        let query = SpokenName.tokens(spoken)
        guard !query.isEmpty else { return [] }
        let key = query.joined(separator: " ")
        let labelled = recipients.filter { namesakes(of: $0).count > 1 && SpokenName.key(label($0)) == key }
        if !labelled.isEmpty { return labelled }
        let sound = SpokenName.sound(spoken)
        let whole = recipients.filter { SpokenName.sound($0.name) == sound }
        // "Maya" may be one person's entire name and another's first name. That is still ambiguous.
        let partial = recipients.filter { recipient in
            let words = SpokenName.tokens(recipient.name).map(SpokenName.sound)
            return query.map(SpokenName.sound).allSatisfy(words.contains)
        }
        if query.count == 1, !partial.isEmpty { return recipients.filter { partial.contains($0) || whole.contains($0) } }
        if !whole.isEmpty { return whole }
        if !partial.isEmpty { return partial }
        guard key.count >= 3 else { return [] }
        return recipients.filter { recipient in
            let words = SpokenName.tokens(recipient.name)
            return query.allSatisfy { part in words.contains { $0.hasPrefix(part) } }
        }
    }
}

enum SpokenName {
    static func tokens(_ value: String) -> [String] {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
    static func key(_ value: String) -> String { tokens(value).joined(separator: " ") }

    /// Names with the same value may be impossible to tell apart by ear. Rough on purpose: it keeps the consonants in
    /// order and a mark for a vowel at the start. Too wide costs one more question. Too narrow could pick for the person.
    static func sound(_ value: String) -> String { tokens(value).map(sound(ofWord:)).joined(separator: " ") }
    private static func sound(ofWord word: String) -> String {
        var text = word
        for (silent, letter) in [("kn", "n"), ("gn", "n"), ("wr", "r"), ("wh", "w"), ("ps", "s")] where text.hasPrefix(silent) {
            text = letter + text.dropFirst(2)
        }
        for (pair, letter) in [("chr", "kr"), ("sch", "s"), ("tch", "c"), ("ph", "f"), ("sh", "s"), ("zh", "s"), ("th", "t"),
                               ("dg", "j"), ("gh", ""), ("ck", "k"), ("ce", "se"), ("ci", "si"), ("cy", "sy"),
                               ("ge", "je"), ("gi", "ji"), ("gy", "jy"), ("ch", "\u{1}"), ("c", "k"), ("q", "k"), ("x", "ks"), ("z", "s"), ("v", "f")] {
            text = text.replacingOccurrences(of: pair, with: letter)
        }
        var result = ""
        for (index, letter) in text.enumerated() {
            if "aeiouy".contains(letter), !(letter == "y" && index == 0) { if index == 0 { result = "a" }; continue }
            if "hw".contains(letter), index > 0 { continue }
            if letter != result.last { result.append(letter) }
        }
        return result.isEmpty ? word : result
    }
}

struct VoiceMessage: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let senderID: String
    let senderName: String
    let text: String
    let sentAt: Date?
}

/// A send the person has already confirmed. `id` is the server's idempotency key.
struct VoiceSend: Codable, Equatable, Sendable {
    static let maximumLength = 2000
    let id: String
    let accountID: String
    let conversationID: String
    let text: String

    static func clean(_ input: String) -> String? {
        let text = input.replacingOccurrences(of: "\u{FFFC}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || text.count > maximumLength ? nil : text
    }
}

enum VoiceFailure: Error, Codable, Equatable, Sendable {
    // This request was not sent. Another try, here or on another device, may have been.
    case signedOut
    case phoneUnreachable
    case phoneLocked
    case offline
    case accountChanged
    case emptyText
    case recipientGone(String)
    case rejected(String)
    case storage
    case expired
    case tooManyUnsettled
    case handsFreeOff
    // The request may or may not have arrived.
    case unconfirmed
    /// This try did not go through, and an earlier one may have. Holds why, without claiming anything about the earlier one.
    case mayHaveArrived(String)
    /// This try did not go through. A hands-free message is with the iPhone, which has not answered yet.
    case stillWaiting(String)
    /// This request was not sent. Some earlier message, not named, may have been.
    case earlierInDoubt(String)

    var spoken: String {
        switch self {
        case .signedOut: "Open OpenChat on your iPhone and sign in first. This request was not sent."
        case .phoneUnreachable: "I can't reach OpenChat on your iPhone. This request was not sent."
        case .phoneLocked: "Your iPhone is locked, so OpenChat did nothing. Unlock it, or allow Watch use while locked in OpenChat on your iPhone."
        case .offline: "OpenChat is offline. This request was not sent."
        case .accountChanged: "The OpenChat account on your iPhone changed. This request was not sent. Please start again."
        case .emptyText: "The message is empty or too long. This request was not sent."
        case let .recipientGone(name): "\(name) is not in your OpenChat conversations any more. This request was not sent."
        case let .rejected(reason): "OpenChat didn't accept that: \(reason) This request was not sent."
        case .storage: "OpenChat couldn't read or save its record of sends, so it did not try to send this."
        case .expired: "That took too long. This request was not sent."
        case .tooManyUnsettled: "\(reason) This request was not sent. Check OpenChat, then clear them in the app."
        case .handsFreeOff: "Hands-free sending is off, or nobody is allowed yet. This request was not sent. Set it up in OpenChat on your iPhone, under Siri and Watch."
        case .unconfirmed: "I couldn't confirm that it arrived. It may already have been sent. If you say the same words again on this device, OpenChat will keep only one copy."
        case let .stillWaiting(reason): "\(reason) Your hands-free message is still waiting for your iPhone."
        case let .earlierInDoubt(reason): "\(reason) This request was not sent. An earlier message may already have been sent. Check OpenChat before you send that one again."
        case let .mayHaveArrived(reason): "\(reason) This try did not go through, but your earlier message may already have been sent. If you say the same words again on this device, OpenChat will keep only one copy."
        }
    }
}

extension VoiceFailure {
    /// For a list or messages that could not be loaded. Says nothing about sending, because a “Sent” may be on the same screen.
    static func loading(_ error: Error) -> String {
        guard let failure = error as? VoiceFailure else { return error.localizedDescription }
        return failure.reason == phoneLocked.reason ? phoneLocked.spoken : failure.reason
    }
    /// Why it failed, without saying whether anything was sent.
    var reason: String {
        switch self {
        case .signedOut: "OpenChat is signed out on your iPhone."
        case .phoneUnreachable: "I can't reach OpenChat on your iPhone."
        case .phoneLocked: "Your iPhone is locked."
        case .offline: "OpenChat is offline."
        case .accountChanged: "The OpenChat account on your iPhone changed."
        case .emptyText: "The message is empty or too long."
        case let .recipientGone(name): "\(name) is not in your OpenChat conversations any more."
        case let .rejected(reason): "OpenChat didn't accept that: \(reason)"
        case .storage: "OpenChat couldn't read its record of sends."
        case .expired: "That took too long."
        case .tooManyUnsettled: "Too many earlier messages are still unconfirmed."
        case .handsFreeOff: "Hands-free sending is off, or nobody is allowed yet."
        case .unconfirmed: "I couldn't confirm that it arrived."
        case let .mayHaveArrived(reason), let .stillWaiting(reason), let .earlierInDoubt(reason): reason
        }
    }
}

extension VoiceFailure: LocalizedError, CustomLocalizedStringResourceConvertible {
    var errorDescription: String? { spoken }
    var localizedStringResource: LocalizedStringResource { "\(spoken)" }
}

/// What voice needs from OpenChat. The iPhone answers from its own signed-in session. The Watch relays to it.
protocol VoiceGateway: Sendable {
    func directory() async throws -> VoiceDirectory
    /// For matching a spoken name before the action runs. May be the last known list.
    func names() async throws -> VoiceDirectory
    func recent(conversationID: String, accountID: String, limit: Int) async throws -> [VoiceMessage]
    func send(_ request: VoiceSend) async throws
    func markRead(conversationID: String, accountID: String) async throws
}

extension VoiceGateway {
    func names() async throws -> VoiceDirectory { try await directory() }
}

/// Words waiting for a yes. Several people means the name was ambiguous and must be chosen first.
struct VoiceDraft: Identifiable {
    let id = UUID()
    let people: [VoiceChat]
    let text: String
}
