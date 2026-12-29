import Foundation
import WatchConnectivity

/// Sends each request to the paired iPhone once. It never replays anything on reconnection.
/// Only an approved hands-free message is queued: see HandsFreeIntents.swift.
final class WatchGateway: NSObject, VoiceGateway, WCSessionDelegate, @unchecked Sendable {
    static let shared = WatchGateway()

    override init() {
        super.init()
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {}

    func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        Task { await keep(context); VoiceRuntime.refreshSpokenNames() }
    }
    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        guard let data = userInfo[HandsFree.resultField] as? Data,
              let result = try? JSONDecoder().decode(ApprovalResult.self, from: data) else { return }
        Task { await finish(result); await MainActor.run { VoiceRuntime.queueChanged() } }
    }

    func session(_ session: WCSession, didFinish transfer: WCSessionUserInfoTransfer, error: Error?) {
        // An error does not prove the iPhone never got it, so the Watch keeps waiting for the answer.
        voiceLog.notice("handed over, error \((error as NSError?)?.code ?? 0)")
    }

    /// Siri can launch the app cold, so give the link a moment before giving up. As the app opens the
    /// link comes up, drops and returns within a fraction of a second, so wait until it holds.
    private func ready() async -> Bool {
        var steady = 0
        for _ in 0..<40 {
            steady = WCSession.default.activationState == .activated && WCSession.default.isReachable ? steady + 1 : 0
            if steady == 4 { return true }
            try? await Task.sleep(for: .milliseconds(150))
        }
        voiceLog.notice("link state \(WCSession.default.activationState.rawValue), reachable \(WCSession.default.isReachable)")
        return false
    }

    private func ask(_ request: WireRequest) async throws -> WireReply {
        guard await ready(), let data = try? JSONEncoder().encode(request) else { throw VoiceFailure.phoneUnreachable }
        let once = Once()
        return try await withCheckedThrowingContinuation { continuation in
            let finish: @Sendable (WireReply?) -> Void = { reply in
                guard once.claim() else { return }
                switch reply {
                case let .failed(failure): continuation.resume(throwing: failure)
                case let reply?: continuation.resume(returning: reply)
                case nil: continuation.resume(throwing: VoiceFailure.unconfirmed)
                }
            }
            WCSession.default.sendMessageData(data, replyHandler: { finish(try? JSONDecoder().decode(WireReply.self, from: $0)) },
                                              errorHandler: { error in
                voiceLog.notice("link error \((error as NSError).code), reachable \(WCSession.default.isReachable)")
                finish(nil)
            })
            Task { try? await Task.sleep(for: .seconds(10)); finish(nil) }
        }
    }

    /// A read changes nothing, so it may be asked twice. A send never is: a send that reports an error
    /// can still have been delivered.
    private func readOnly(_ request: WireRequest) async throws -> WireReply {
        if let first = try await answered(request) { return first }
        do { return try await ask(request) } catch VoiceFailure.unconfirmed { throw VoiceFailure.phoneUnreachable }
    }

    private func answered(_ request: WireRequest) async throws -> WireReply? {
        do { return try await ask(request) } catch VoiceFailure.unconfirmed { return nil }
    }

    func directory() async throws -> VoiceDirectory {
        do {
            guard case let .directory(value) = try await readOnly(.directory) else { throw VoiceFailure.phoneUnreachable }
            try? JSONEncoder().encode(value).write(to: Self.namesFile, options: [.atomic, .completeFileProtection])
            return value
        } catch VoiceFailure.signedOut {
            try? FileManager.default.removeItem(at: Self.namesFile)
            throw VoiceFailure.signedOut
        }
    }

    /// Siri matches names before it brings this app forward, when the iPhone cannot be asked.
    /// The action itself always checks the live list again.
    func names() async throws -> VoiceDirectory {
        if WCSession.default.isReachable { return try await directory() }
        guard let data = try? Data(contentsOf: Self.namesFile),
              let saved = try? JSONDecoder().decode(VoiceDirectory.self, from: data) else { throw VoiceFailure.phoneUnreachable }
        return saved
    }
    private static let namesFile = URL.cachesDirectory.appendingPathComponent("openchat-names.json")

    func recent(conversationID: String, accountID: String, limit: Int) async throws -> [VoiceMessage] {
        guard case let .messages(value) = try await readOnly(.recent(conversationID: conversationID, accountID: accountID, limit: limit))
        else { throw VoiceFailure.phoneUnreachable }
        return value
    }
    func send(_ request: VoiceSend) async throws {
        guard case .done = try await ask(.send(request)) else { throw VoiceFailure.unconfirmed }
    }
    func markRead(conversationID: String, accountID: String) async throws {
        _ = try await readOnly(.markRead(conversationID: conversationID, accountID: accountID))
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    func claim() -> Bool { lock.withLock { defer { used = true }; return !used } }
}
