import SwiftUI
import UserNotifications
import WatchConnectivity

/// The iPhone's side of hands-free sending. Each approval is written down before any work starts and gets one
/// attempt, however often it is delivered and even if the app is stopped halfway.
actor ApprovalDesk {
    struct Rules: Sendable { let on: Bool; let unlocked: Bool; let allowed: Set<String> }
    private struct Entry: Codable {
        let digest: String, accountID: String, conversationID: String, label: String
        var messageID: String? // Missing before 0.5.0, when it was always the approval's own id.
        let at: Date
        var outcome: ApprovalOutcome?
    }

    private let gateway: any VoiceGateway
    private let ledgerFile: URL
    private let rules: @Sendable (_ accountID: String) async -> Rules
    private let now: @Sendable () -> Date
    private var working: Set<String> = []

    init(gateway: any VoiceGateway, ledgerFile: URL = .applicationSupportDirectory.appendingPathComponent("openchat-approvals.json"),
         now: @escaping @Sendable () -> Date = { Date() }, rules: @escaping @Sendable (String) async -> Rules) {
        self.gateway = gateway; self.ledgerFile = ledgerFile; self.now = now; self.rules = rules
    }

    /// Nil when there is nothing to report: the same approval is already being handled, or its id was reused for something else.
    func handle(_ approval: Approval) async -> ApprovalResult? {
        // No await before the entry is saved, so two deliveries cannot both get past this point.
        guard working.insert(approval.id).inserted else { return nil }
        defer { working.remove(approval.id) }
        do {
            var ledger = try read()
            if let earlier = ledger[approval.id] {
                guard earlier.digest == approval.digest else { return nil }
                if let outcome = earlier.outcome {
                    return ApprovalResult(id: approval.id, label: approval.label, outcome: outcome, isRepeat: true)
                }
                return await finish(approval.id, earlier)
            }
            // An approval cannot outlive its entry: it expires long before this.
            ledger = ledger.filter { now().timeIntervalSince($0.value.at) < 86_400 }
            ledger[approval.id] = Entry(digest: approval.digest, accountID: approval.accountID,
                                        conversationID: approval.conversationID, label: approval.label, messageID: approval.messageID, at: now())
            try write(ledger)
        } catch { return ApprovalResult(id: approval.id, label: approval.label, outcome: approval.isRepeat ? .unknown : .notSent(.storage)) }
        var outcome = await attempt(approval)
        // Not sending now says nothing about an earlier try with the same message id.
        if approval.isRepeat {
            if case .notSent = outcome { outcome = .unknown }
            if outcome == .sent { outcome = .once }
        }
        record(approval.id, outcome)
        return ApprovalResult(id: approval.id, label: approval.label, outcome: outcome)
    }

    /// Approvals cut short when the app was stopped. Looks for the message. Never sends it.
    func settleUnfinished() async -> [ApprovalResult] {
        var results: [ApprovalResult] = []
        for id in ((try? read()) ?? [:]).keys {
            // Read again each time: a delivery may have finished this one while an earlier lookup was running.
            guard let entry = (try? read())?[id], entry.outcome == nil, working.insert(id).inserted else { continue }
            results.append(await finish(id, entry))
            working.remove(id)
        }
        return results
    }

    private func finish(_ id: String, _ entry: Entry) async -> ApprovalResult {
        let outcome: ApprovalOutcome = await arrived(entry.messageID ?? id, entry.conversationID, entry.accountID) ? .sent : .unknown
        record(id, outcome)
        return ApprovalResult(id: id, label: entry.label, outcome: outcome)
    }

    private func attempt(_ approval: Approval) async -> ApprovalOutcome {
        if let refusal = await refusal(approval) { return .notSent(refusal) }
        do {
            let directory = try await gateway.directory()
            guard directory.accountID == approval.accountID else { return .notSent(.accountChanged) }
            guard let person = HandsFreeNames.offered(directory).first(where: { $0.id == approval.conversationID }),
                  approval.label == person.name || approval.label == directory.label(person)
            else { return .notSent(.recipientGone(approval.label)) }
        } catch { return .notSent(error as? VoiceFailure ?? .offline) }
        // The answer above took time, and the switch, the lock or the clock may have moved.
        if let refusal = await refusal(approval) { return .notSent(refusal) }
        if approval.isRepeat, await arrived(approval.messageID, approval.conversationID, approval.accountID) { return .once }
        do {
            try await gateway.send(VoiceSend(id: approval.messageID, accountID: approval.accountID,
                                             conversationID: approval.conversationID, text: approval.text))
            return .sent
        } catch {
            let failure = error as? VoiceFailure ?? .unconfirmed
            guard failure == .unconfirmed else { return .notSent(failure) }
            return await arrived(approval.messageID, approval.conversationID, approval.accountID) ? .sent : .unknown
        }
    }

    private func refusal(_ approval: Approval) async -> VoiceFailure? {
        let rules = await rules(approval.accountID), now = now()
        guard approval.approvedAt <= now + 30, approval.expiresAt <= approval.approvedAt + HandsFree.lifetime,
              now + HandsFree.sendTime <= approval.expiresAt else { return .expired }
        guard rules.on else { return .handsFreeOff }
        guard rules.unlocked else { return .phoneLocked }
        guard rules.allowed.contains(approval.conversationID) else { return .recipientGone(approval.label) }
        guard VoiceSend.clean(approval.text) == approval.text else { return .emptyText }
        return nil
    }

    private func arrived(_ id: String, _ conversationID: String, _ accountID: String) async -> Bool {
        let recent = try? await gateway.recent(conversationID: conversationID, accountID: accountID, limit: 50)
        return recent?.contains { $0.id == id } ?? false
    }

    // MARK: Ledger

    private func record(_ id: String, _ outcome: ApprovalOutcome) {
        guard var ledger = try? read() else { return } // Stays unfinished, which can never cause a second send.
        ledger[id]?.outcome = outcome
        try? write(ledger)
    }
    /// An unreadable ledger stops everything. Treating it as empty could send twice.
    private func read() throws -> [String: Entry] {
        guard FileManager.default.fileExists(atPath: ledgerFile.path) else { return [:] }
        return try JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: ledgerFile))
    }
    private func write(_ ledger: [String: Entry]) throws {
        try FileManager.default.createDirectory(at: ledgerFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(ledger).write(to: ledgerFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

/// The switch and the allowed people, and keeping the Watch's copy of them current.
@MainActor enum HandsFreeSettings {
    static var on: Bool { UserDefaults.standard.bool(forKey: HandsFree.switchKey) }
    static func allowed(_ accountID: String) -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: HandsFree.allowedKey(accountID)) ?? [])
    }
    static func allow(_ id: String, _ yes: Bool, accountID: String) {
        var ids = allowed(accountID)
        if yes { ids.insert(id) } else { ids.remove(id) }
        UserDefaults.standard.set(ids.sorted(), forKey: HandsFree.allowedKey(accountID))
    }

    private static var latest: HandsFreeNames?
    static func publish(_ directory: VoiceDirectory?) {
        latest = directory.flatMap { on ? HandsFreeNames(allowed: allowed($0.accountID), from: $0) : nil } ?? .off
        push()
    }
    static func push() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              let latest, let data = try? JSONEncoder().encode(latest) else { return }
        try? WCSession.default.updateApplicationContext([HandsFree.namesField: data])
    }

    static func askToNotify() async { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
    static func notify(_ result: ApprovalResult) async {
        let content = UNMutableNotificationContent()
        content.title = "OpenChat from your Watch"
        content.body = result.spoken
        content.sound = .default
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "hands-free-\(result.id)", content: content, trigger: nil))
    }
}

struct HandsFreeSection: View {
    @EnvironmentObject private var session: SessionStore
    @AppStorage(HandsFree.switchKey) private var on = false
    @State private var allowed: Set<String> = []

    var body: some View {
        Section {
            Toggle("Send by voice from Watch without a tap", isOn: $on)
            if on, let directory = session.voiceDirectory {
                ForEach(HandsFreeNames.offered(directory)) { person in
                    Toggle(directory.label(person), isOn: Binding(
                        get: { allowed.contains(person.id) },
                        set: { yes in
                            HandsFreeSettings.allow(person.id, yes, accountID: directory.accountID)
                            allowed = HandsFreeSettings.allowed(directory.accountID)
                            HandsFreeSettings.publish(directory)
                        }))
                }
            }
        } header: { Text("Hands-free (test)") } footer: {
            Text(on ? "Choose who your Watch may message this way. Siri repeats the name and the words and waits for your yes. Your iPhone then has five minutes to send. While this iPhone is locked it sends nothing, unless Watch use while locked is on above."
                    : "Off. Your Watch asks you to tap Send.")
        }
        .onAppear { allowed = HandsFreeSettings.allowed(session.voiceDirectory?.accountID ?? "") }
        .onChange(of: on) { _, isOn in
            HandsFreeSettings.publish(session.voiceDirectory)
            if isOn { Task { await HandsFreeSettings.askToNotify() } }
        }
    }
}

extension SessionStore {
    var voiceDirectory: VoiceDirectory? {
        guard phase == .signedIn, let me = currentUser else { return nil }
        return VoiceDirectory(accountID: me.id, accountName: me.displayName, recipients: conversations.map { $0.voiceRecipient(me: me.id) })
    }
}
