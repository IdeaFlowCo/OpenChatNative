import AppIntents
import OSLog

/// Stages only. Never names or message text.
let voiceLog = Logger(subsystem: "com.jacobcole.openchat", category: "voice")

/// Set by each app at launch: the iPhone uses its own session, the Watch relays to the iPhone.
enum VoiceRuntime {
    nonisolated(unsafe) static var messenger = VoiceMessenger(gateway: UnavailableGateway(), memory: .standard())
    static func refreshSpokenNames() { OpenChatShortcuts.updateAppShortcutParameters() }
}

private struct UnavailableGateway: VoiceGateway {
    func directory() async throws -> VoiceDirectory { throw VoiceFailure.signedOut }
    func recent(conversationID: String, accountID: String, limit: Int) async throws -> [VoiceMessage] { throw VoiceFailure.signedOut }
    func send(_ request: VoiceSend) async throws { throw VoiceFailure.signedOut }
    func markRead(conversationID: String, accountID: String) async throws { throw VoiceFailure.signedOut }
}

struct RecipientEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "OpenChat person or group"
    static let defaultQuery = RecipientQuery()
    let id: String
    let label: String
    let detail: String?

    init(_ recipient: VoiceRecipient, in directory: VoiceDirectory) {
        id = recipient.id
        label = directory.label(recipient)
        detail = recipient.detail
    }
    var displayRepresentation: DisplayRepresentation {
        guard let detail else { return DisplayRepresentation(title: "\(label)") }
        return DisplayRepresentation(title: "\(label)", subtitle: "\(detail)")
    }
}

struct RecipientQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [RecipientEntity] {
        let directory = try await VoiceRuntime.messenger.gateway.directory()
        return directory.recipients.filter { identifiers.contains($0.id) }.map { RecipientEntity($0, in: directory) }
    }
    /// Returning several people makes the system ask which one.
    func entities(matching string: String) async throws -> [RecipientEntity] {
        let directory = try await VoiceRuntime.messenger.gateway.directory()
        return directory.matches(string).filter(\.canPost).map { RecipientEntity($0, in: directory) }
    }
    func suggestedEntities() async throws -> [RecipientEntity] {
        let directory = try await VoiceRuntime.messenger.gateway.directory()
        return directory.recipients.filter(\.canPost).map { RecipientEntity($0, in: directory) }
    }
}

extension AppIntent {
    /// Throws if the person cancels, so nothing after this line runs without a yes.
    @MainActor func confirmSend(label: String, text: String) async throws {
        let words = VoiceMessenger.confirmation(label: label, text: text)
        voiceLog.notice("confirmation requested")
        do {
            if #available(iOS 18.0, watchOS 11.0, macCatalyst 18.0, macOS 15.0, *) {
                try await requestConfirmation(actionName: .send, dialog: "\(words)")
            } else {
                try await requestConfirmation(result: .result(dialog: "\(words)"), confirmationActionName: .send)
            }
        } catch {
            voiceLog.notice("not confirmed: \(String(describing: type(of: error)), privacy: .public) \((error as NSError).code)")
            throw error
        }
        voiceLog.notice("confirmed")
    }
}

struct SendOpenChatMessageIntent: AppIntent {
    static let title: LocalizedStringResource = "Send OpenChat Message"
    static let description = IntentDescription("Sends a message after you confirm the person and the words.")
    // The device you are speaking to must be unlocked. See docs/watch-voice.md before relaxing this.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = false

    @Parameter(title: "To", requestValueDialog: "Who should get it?")
    var recipient: RecipientEntity
    @Parameter(title: "Message", requestValueDialog: "What do you want to say?")
    var text: String

    static var parameterSummary: some ParameterSummary { Summary("Send \(\.$text) to \(\.$recipient)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let voice = VoiceRuntime.messenger
        let directory = try await voice.gateway.directory()
        guard var person = directory.recipients.first(where: { $0.id == recipient.id }) else {
            throw VoiceFailure.recipientGone(recipient.label)
        }
        let namesakes = directory.soundalikes(of: person).filter(\.canPost)
        if namesakes.count > 1 {
            let choice = try await $recipient.requestDisambiguation(
                among: namesakes.map { RecipientEntity($0, in: directory) },
                dialog: "Which \(person.name)?")
            guard let chosen = namesakes.first(where: { $0.id == choice.id }) else { throw VoiceFailure.recipientGone(person.name) }
            person = chosen
        }
        guard let words = VoiceSend.clean(text) else { throw VoiceFailure.emptyText }
        let label = directory.label(person)
        try await confirmSend(label: label, text: words)
        try await voice.sendConfirmed(words, to: person, accountID: directory.accountID)
        return .result(dialog: "Sent to \(label).")
    }
}

struct ReadOpenChatMessagesIntent: AppIntent {
    static let title: LocalizedStringResource = "Read Unread OpenChat Messages"
    static let description = IntentDescription("Reads your unread messages aloud. They stay unread.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = false

    @Parameter(title: "From") var recipient: RecipientEntity?

    static var parameterSummary: some ParameterSummary { Summary("Read unread messages from \(\.$recipient)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let voice = VoiceRuntime.messenger
        let directory = try await voice.gateway.directory()
        var only: VoiceRecipient?
        if let recipient {
            only = directory.recipients.first { $0.id == recipient.id }
            guard only != nil else { throw VoiceFailure.recipientGone(recipient.label) }
        }
        let reading = try await voice.read(from: only, in: directory)
        return .result(dialog: "\(reading.spoken)")
    }
}

struct ReplyOpenChatIntent: AppIntent {
    static let title: LocalizedStringResource = "Reply in OpenChat"
    static let description = IntentDescription("Replies to the conversation you just heard, after you confirm the person and the words.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = false

    @Parameter(title: "To") var recipient: RecipientEntity?
    @Parameter(title: "Reply", requestValueDialog: "What's your reply?") var text: String

    static var parameterSummary: some ParameterSummary { Summary("Reply \(\.$text) to \(\.$recipient)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let voice = VoiceRuntime.messenger
        let directory = try await voice.gateway.directory()
        let person: VoiceRecipient
        if let recipient {
            guard let named = directory.recipients.first(where: { $0.id == recipient.id }) else {
                throw VoiceFailure.recipientGone(recipient.label)
            }
            person = try await choose(directory.soundalikes(of: named).filter(\.canPost), "Which \(named.name)?", directory)
        } else {
            switch await voice.replyTarget(in: directory) {
            case let .one(only): person = only
            case let .choose(several): person = try await choose(several, "Reply to whom?", directory)
            case .nobody:
                let answer = try await $recipient.requestValue("Who do you want to reply to?")
                guard let named = directory.recipients.first(where: { $0.id == answer.id }) else {
                    throw VoiceFailure.recipientGone(answer.label)
                }
                person = named
            }
        }
        guard let words = VoiceSend.clean(text) else { throw VoiceFailure.emptyText }
        let label = directory.label(person)
        try await confirmSend(label: label, text: words)
        try await voice.sendConfirmed(words, to: person, accountID: directory.accountID)
        return .result(dialog: "Replied to \(label).")
    }

    @MainActor private func choose(_ people: [VoiceRecipient], _ question: String, _ directory: VoiceDirectory) async throws -> VoiceRecipient {
        if people.count == 1 { return people[0] }
        guard !people.isEmpty else { throw VoiceFailure.recipientGone("That person") }
        let choice = try await $recipient.requestDisambiguation(
            among: people.map { RecipientEntity($0, in: directory) }, dialog: "\(question)")
        guard let chosen = people.first(where: { $0.id == choice.id }) else { throw VoiceFailure.recipientGone(choice.label) }
        return chosen
    }
}

/// Every phrase must contain the app name, and may hold at most one parameter.
/// Free text cannot go in a phrase, so Siri asks for the words in a second turn.
struct OpenChatShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SendOpenChatMessageIntent(), phrases: [
            "Send a message with \(.applicationName)",
            "Send a message in \(.applicationName)",
            "Send an \(.applicationName) message",
            "New \(.applicationName) message",
            "Message \(\.$recipient) with \(.applicationName)",
            "Message \(\.$recipient) in \(.applicationName)",
            "Send an \(.applicationName) message to \(\.$recipient)",
        ], shortTitle: "Send Message", systemImageName: "paperplane.fill")
        AppShortcut(intent: ReadOpenChatMessagesIntent(), phrases: [
            "Read my \(.applicationName) messages",
            "Read my unread \(.applicationName) messages",
            "Check my \(.applicationName) messages",
            "What's new in \(.applicationName)",
        ], shortTitle: "Read Unread", systemImageName: "speaker.wave.2.fill")
        AppShortcut(intent: ReplyOpenChatIntent(), phrases: [
            "Reply in \(.applicationName)",
            "Reply with \(.applicationName)",
            "Reply to my \(.applicationName) message",
        ], shortTitle: "Reply", systemImageName: "arrowshape.turn.up.left.fill")
    }
}
