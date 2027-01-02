import Foundation

/// The rules every voice route shares: Siri on iPhone, Siri on Watch, and the Watch app's own buttons.
struct VoiceMessenger: Sendable {
    enum ReplyTarget: Equatable { case one(VoiceRecipient), choose([VoiceRecipient]), nobody }
    struct Reading: Equatable { let spoken: String; let recipients: [VoiceRecipient] }

    let gateway: any VoiceGateway
    let memory: VoiceMemory
    var now: @Sendable () -> Date = { Date() }

    // MARK: Sending

    static func confirmation(label: String, text: String) -> String { "Send to \(label): “\(text)”?" }

    /// `once`: these words were already unsettled, so this made sure of one copy instead of sending another.
    enum Delivery: Equatable {
        case sent, once
        func spoken(_ label: String, sent verb: String = "Sent to") -> String {
            self == .sent ? "\(verb) \(label)."
                : "OpenChat has your message to \(label), once. Say it again if you want to send another copy."
        }
    }

    /// Call only after the person has confirmed this recipient and these words. `id` and `again`: see `VoiceMemory.reserve`.
    @discardableResult
    func sendConfirmed(_ text: String, to recipient: VoiceRecipient, accountID: String, id: String? = nil, again: Bool = false) async throws -> Delivery {
        guard let text = VoiceSend.clean(text) else { throw VoiceFailure.emptyText }
        return try await memory.alone(accountID: accountID, conversationID: recipient.id, text: text) {
            try await send(text, to: recipient, accountID: accountID, id, again)
        }
    }

    private func send(_ text: String, to recipient: VoiceRecipient, accountID: String, _ id: String?, _ again: Bool) async throws -> Delivery {
        let (id, tries) = try await memory.reserve(accountID: accountID, conversationID: recipient.id, text: text, now: now(), id: id, again: again)
        let isRepeat = tries > 1
        let request = VoiceSend(id: id, accountID: accountID, conversationID: recipient.id, text: text)
        do {
            guard recipient.canPost else { throw VoiceFailure.rejected("Only admins can post in \(recipient.name).") }
            if isRepeat, await arrived(request) {
                await memory.settle(id, tries: tries)
                return .once
            }
            try await deliver(request)
            await memory.settle(id, tries: tries)
            return isRepeat ? .once : .sent
        } catch {
            let failure = error as? VoiceFailure ?? .unconfirmed
            // A failure now says nothing about an earlier try.
            if failure != .unconfirmed, await memory.giveUp(id) { throw failure }
            // Settled meanwhile by the answer to a hands-free try, so OpenChat has it.
            guard await memory.promise(id, now: now()) else { return .once }
            if failure == .unconfirmed { throw failure }
            throw VoiceFailure.mayHaveArrived(failure.reason)
        }
    }

    /// The people list, for an action or a screen. If it fails while a send is unsettled, the failure must say so too.
    func directory() async throws -> VoiceDirectory {
        do { return try await gateway.directory() } catch { throw await honest(error) }
    }
    func honest(_ error: Error) async -> Error {
        guard let failure = error as? VoiceFailure else { return error }
        // Says nothing about repeating words, so it need not hold any back.
        switch (await memory.standing(now: now()), failure) {
        case (_, .unconfirmed), (_, .mayHaveArrived), (.settled, _): return failure
        case (.waiting, _): return VoiceFailure.stillWaiting(failure.reason)
        case (.doubtful, _): return VoiceFailure.earlierInDoubt(failure.reason)
        }
    }
    /// For a yes that was never given.
    func cancelled() async -> String {
        switch await memory.standing(now: now()) {
        case .settled: "Cancelled. This message was not sent."
        case .waiting: "Cancelled. Your earlier hands-free message is still waiting for your iPhone."
        case .doubtful: "Cancelled. An earlier message may already have been sent."
        }
    }

    private func deliver(_ request: VoiceSend) async throws {
        do { try await gateway.send(request) } catch {
            guard (error as? VoiceFailure ?? .unconfirmed) == .unconfirmed else { throw error }
            // Look before resending. The server collapses a repeated id into one message,
            // but a needless resend can still wake its assistant twice.
            if await arrived(request) { return }
            // The first attempt may still be in flight, so any failure here stays unconfirmed.
            do { try await gateway.send(request) } catch { throw VoiceFailure.unconfirmed }
        }
    }

    private func arrived(_ request: VoiceSend) async -> Bool {
        let recent = try? await gateway.recent(conversationID: request.conversationID, accountID: request.accountID, limit: 20)
        return recent?.contains { $0.id == request.id } ?? false
    }

    // MARK: Hearing

    func read(from only: VoiceRecipient? = nil, in directory: VoiceDirectory) async throws -> Reading {
        let waiting = directory.recipients.filter { $0.unread > 0 && (only == nil || $0.id == only?.id) }
        guard !waiting.isEmpty else {
            return Reading(spoken: only.map { "No unread messages from \(directory.label($0))." }
                ?? "You have no unread OpenChat messages.", recipients: [])
        }
        var parts: [String] = []
        let chosen = Array(waiting.prefix(3))
        for recipient in chosen {
            let messages = try await gateway.recent(conversationID: recipient.id, accountID: directory.accountID, limit: 20)
                .filter { $0.senderID != directory.accountID }
            let shown = messages.suffix(min(recipient.unread, 3))
            let label = directory.label(recipient)
            var line = shown.map { message in
                (recipient.isGroup ? "In \(label), \(message.senderName) says: " : "\(label) says: ") + Self.speakable(message.text)
            }.joined(separator: " ")
            if recipient.unread > shown.count {
                let more = recipient.unread - shown.count
                line += " \(more) earlier \(more == 1 ? "message" : "messages") not read out."
            }
            parts.append(line)
        }
        if waiting.count > chosen.count {
            let more = waiting.count - chosen.count
            parts.append("\(more) more \(more == 1 ? "conversation has" : "conversations have") unread messages.")
        }
        await memory.remember(.init(accountID: directory.accountID, conversationIDs: chosen.map(\.id), at: now()))
        return Reading(spoken: parts.joined(separator: " "), recipients: chosen)
    }

    static func speakable(_ text: String) -> String {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if flat.isEmpty { return "an attachment." }
        if flat.count > 240 { return flat.prefix(240) + "… The rest is in OpenChat." }
        return ".!?…".contains(flat.last!) ? flat : flat + "."
    }

    /// Who "reply" means. Only a single conversation just read aloud, or the only unread one, is certain.
    func replyTarget(in directory: VoiceDirectory) async -> ReplyTarget {
        let heard = await memory.heard(accountID: directory.accountID, now: now())
        let recent = directory.recipients.filter { heard.contains($0.id) && $0.canPost }
        if recent.count == 1 { return .one(recent[0]) }
        if recent.count > 1 { return .choose(recent) }
        let unread = directory.recipients.filter { $0.unread > 0 && $0.canPost }
        if unread.count == 1 { return .one(unread[0]) }
        return unread.isEmpty ? .nobody : .choose(unread)
    }
}
