import AppIntents
import UserNotifications
import WatchConnectivity

/// Someone the owner has allowed for hands-free sending. Read only from the Watch's own copy.
struct AllowedPerson: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "OpenChat person"
    static let defaultQuery = AllowedPersonQuery()
    /// Not the bare conversation id. The system mixes up two kinds of person that share an id, and the
    /// ordinary “Message Maya with OpenChat” phrases disappear.
    let id: String
    let label: String
    init(_ person: VoiceRecipient, _ label: String) { id = "hands-free:" + person.id; self.label = label }
    func means(_ person: VoiceRecipient) -> Bool { id == "hands-free:" + person.id }
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(label)") }
}

struct AllowedPersonQuery: EntityStringQuery {
    private func people(_ pick: (HandsFreeNames) -> [VoiceRecipient]) async -> [AllowedPerson] {
        guard let names = try? await HandsFreeStore.shared.names() else { return [] }
        return pick(names).map { AllowedPerson($0, names.label($0)) }
    }
    func entities(for identifiers: [String]) async throws -> [AllowedPerson] {
        await people { $0.directory.recipients.filter { person in identifiers.contains { $0 == AllowedPerson(person, "").id } } }
    }
    func entities(matching string: String) async throws -> [AllowedPerson] { await people { $0.directory.matches(string) } }
    func suggestedEntities() async throws -> [AllowedPerson] { await people { $0.directory.recipients } }
}

/// Runs without opening the app, so the system's own questions stay visible and can be answered by voice.
struct HandsFreeSendIntent: AppIntent {
    static let title: LocalizedStringResource = "Send Hands-Free"
    static let description = IntentDescription("Asks who and what, waits for your yes, then gives the message to your iPhone to send.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = false

    // Optional so that perform() can say the feature is off before asking anything.
    @Parameter(title: "To") var allowed: AllowedPerson?
    @Parameter(title: "Message") var text: String?

    static var parameterSummary: some ParameterSummary { Summary("Send \(\.$text) to \(\.$allowed) hands-free") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        do { return .result(dialog: "\(try await run())") } catch { throw await VoiceRuntime.messenger.honest(error) }
    }

    @MainActor private func run() async throws -> String {
        await WatchGateway.shared.takeNames()
        let names = try await HandsFreeStore.shared.names()

        let named: AllowedPerson
        if let allowed { named = allowed } else { named = try await $allowed.requestValue("Who should get it?") }
        guard var person = names.directory.recipients.first(where: { named.means($0) }) else { throw VoiceFailure.recipientGone(named.label) }
        let namesakes = names.directory.soundalikes(of: person)
        // Choosing between two people already answered this question.
        if namesakes.count > 1, allowed != nil {
            let choice = try await $allowed.requestDisambiguation(
                among: namesakes.map { AllowedPerson($0, names.label($0)) }, dialog: "Which \(person.name)?")
            guard let chosen = namesakes.first(where: { choice.means($0) }) else { throw VoiceFailure.recipientGone(person.name) }
            person = chosen
        }

        let spoken: String
        if let text { spoken = text } else { spoken = try await $text.requestValue("What do you want to say?") }
        guard let words = VoiceSend.clean(spoken) else { throw VoiceFailure.emptyText }

        let label = names.label(person)
        let account = names.directory.accountID, memory = VoiceRuntime.messenger.memory
        let again = await memory.isUnsettled(accountID: account, conversationID: person.id, text: words)
        try await confirmSend(label: label, text: words, first: again ? "This may already have been sent. OpenChat will keep only one copy. " : "")

        // Only a yes gets here. The clock starts now, not when the question was asked.
        try await WatchGateway.shared.queue(
            Approval(accountID: account, conversationID: person.id, label: label, text: words, approvedAt: Date()), memory)
        return HandsFreeStore.queued(label)
    }
}

struct HandsFreeStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Check Hands-Free Message"
    static let description = IntentDescription("Says whether your iPhone has sent your last hands-free message.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = false

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        await WatchGateway.shared.settle()
        let words = await HandsFreeStore.shared.status(now: Date()) ?? "You haven't sent anything hands-free today."
        return .result(dialog: "\(words)")
    }
}

extension WatchGateway {
    /// The system keeps the newest list the iPhone published, even if it arrived while this Watch was locked.
    func takeNames() async {
        guard await activated() else { return }
        await keep(WCSession.default.receivedApplicationContext)
    }
    func keep(_ context: [String: Any]) async {
        guard let data = context[HandsFree.namesField] as? Data, let names = try? JSONDecoder().decode(HandsFreeNames.self, from: data) else { return }
        await HandsFreeStore.shared.save(names)
    }

    /// Hands the approval to the system, which delivers it when it can, with neither app in front.
    func queue(_ yes: Approval, _ memory: VoiceMemory) async throws {
        guard await activated() else { throw VoiceFailure.phoneUnreachable }
        var approval = yes, data = Data()
        (approval.messageID, approval.isRepeat) = try await memory.reserve(
            accountID: yes.accountID, conversationID: yes.conversationID, text: yes.text, now: yes.approvedAt)
        do {
            data = try JSONEncoder().encode(approval)
            try await HandsFreeStore.shared.add(approval)
        } catch {
            _ = await memory.giveUp(approval.messageID)
            throw VoiceFailure.storage
        }
        WCSession.default.transferUserInfo([HandsFree.approvalField: data])
        voiceLog.notice("approval queued, \(WCSession.default.outstandingUserInfoTransfers.count) waiting")
        await Self.warnIfNoAnswer(approval)
    }

    /// Lets results that have already reached the Watch land before anyone asks about them.
    func settle() async {
        guard await activated() else { return }
        for _ in 0..<10 where WCSession.default.hasContentPending { try? await Task.sleep(for: .milliseconds(200)) }
        try? await Task.sleep(for: .milliseconds(200))
    }

    func finish(_ result: ApprovalResult) async {
        guard let waiting = await HandsFreeStore.shared.finish(result) else { return }
        await VoiceRuntime.messenger.memory.apply(result.outcome, to: waiting.messageID ?? waiting.id)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [result.id])
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [result.id])
    }

    /// An iPhone that never got the approval cannot say so. The Watch must.
    private static func warnIfNoAnswer(_ approval: Approval) async {
        let content = UNMutableNotificationContent()
        content.title = "OpenChat"
        content.body = HandsFreeStore.noAnswer(approval.label)
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: HandsFree.lifetime + 15, repeats: false)
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: approval.id, content: content, trigger: trigger))
    }

    private func activated() async -> Bool {
        for _ in 0..<20 where WCSession.default.activationState != .activated { try? await Task.sleep(for: .milliseconds(150)) }
        return WCSession.default.activationState == .activated
    }
}

/// The iPhone's list plus the hands-free actions. A separate copy because the build tool that registers
/// phrases ignores `#if` inside the list. Every phrase must contain the app name, and may hold at most one parameter.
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
        AppShortcut(intent: HandsFreeSendIntent(), phrases: [
            "Send hands free with \(.applicationName)",
            "Send a hands free \(.applicationName) message",
            "Message \(\.$allowed) hands free with \(.applicationName)",
        ], shortTitle: "Hands-Free", systemImageName: "waveform")
        AppShortcut(intent: HandsFreeStatusIntent(), phrases: [
            "Did \(.applicationName) send my message",
            "Did my \(.applicationName) message send",
        ], shortTitle: "Did It Send?", systemImageName: "questionmark.bubble")
    }
}
