import Foundation
import WatchConnectivity

/// Sends each request to the paired iPhone once. It never queues or replays anything on reconnection.
final class WatchGateway: NSObject, VoiceGateway, WCSessionDelegate, @unchecked Sendable {
    static let shared = WatchGateway()

    override init() {
        super.init()
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {}

    /// Siri can launch the app cold, so give the link a moment before giving up.
    private func ready() async -> Bool {
        for _ in 0..<20 {
            if WCSession.default.activationState == .activated, WCSession.default.isReachable { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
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
                                              errorHandler: { _ in finish(nil) })
            Task { try? await Task.sleep(for: .seconds(10)); finish(nil) }
        }
    }

    /// A read that got no answer changed nothing, so say the iPhone is unreachable.
    private func readOnly(_ request: WireRequest) async throws -> WireReply {
        do { return try await ask(request) } catch VoiceFailure.unconfirmed { throw VoiceFailure.phoneUnreachable }
    }

    func directory() async throws -> VoiceDirectory {
        guard case let .directory(value) = try await readOnly(.directory) else { throw VoiceFailure.phoneUnreachable }
        return value
    }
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
