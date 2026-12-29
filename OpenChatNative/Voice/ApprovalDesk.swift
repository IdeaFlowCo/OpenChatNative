import Foundation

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
                guard let outcome = earlier.outcome else { return await finish(approval.id, earlier) }
                // Used. Never sent again, but the message may have turned up since the first answer.
                // Then the person must hear it: the Watch is about to forget the message id.
                let latest = outcome == .sent ? .sent : await settled(outcome, approval)
                if latest != outcome { record(approval.id, latest) }
                return ApprovalResult(id: approval.id, label: approval.label, outcome: latest, isRepeat: latest == outcome)
            }
            // An approval cannot outlive its entry: it expires long before this.
            ledger = ledger.filter { now().timeIntervalSince($0.value.at) < Self.kept }
            ledger[approval.id] = Entry(digest: approval.digest, accountID: approval.accountID,
                                        conversationID: approval.conversationID, label: approval.label, messageID: approval.messageID, at: now())
            try write(ledger)
        } catch {
            // Without the ledger, this same approval may have been used before.
            return ApprovalResult(id: approval.id, label: approval.label, outcome: await settled(.unknown, approval))
        }
        let outcome = await settled(await attempt(approval), approval)
        record(approval.id, outcome)
        return ApprovalResult(id: approval.id, label: approval.label, outcome: outcome)
    }

    /// Every answer passes through here. Not sending now says nothing about another try with the same message id,
    /// so look for the message before reporting anything but success.
    private func settled(_ outcome: ApprovalOutcome, _ approval: Approval) async -> ApprovalOutcome {
        switch outcome {
        case .once: return .once
        case .sent: return approval.isRepeat ? .once : .sent
        case .notSent, .unknown:
            if await arrived(approval.messageID, approval.conversationID, approval.accountID) { return .once }
            // So old that the ledger may have forgotten using it.
            let forgotten = now().timeIntervalSince(approval.approvedAt) > Self.kept - 3600
            return approval.isRepeat || forgotten ? .unknown : outcome
        }
    }
    private static let kept: TimeInterval = 86_400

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
        if await arrived(approval.messageID, approval.conversationID, approval.accountID) { return .once }
        // The answers above took time, and the switch, the lock or the clock may have moved.
        if let refusal = await refusal(approval) { return .notSent(refusal) }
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
        var options: Data.WritingOptions = [.atomic]
        #if !os(macOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try JSONEncoder().encode(ledger).write(to: ledgerFile, options: options)
    }
}
