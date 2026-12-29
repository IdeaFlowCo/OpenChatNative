import Foundation
import Combine
import SocketIO

@MainActor
final class ChatSocket: ObservableObject {
    @Published private(set) var isConnected = false

    var onMessage: ((Message) -> Void)?
    var onConversationChanged: (() -> Void)?

    private let manager: SocketManager
    private let socket: SocketIOClient
    private let token: String
    private let decoder = JSONDecoder()

    init(baseURL: URL, token: String) {
        self.token = token
        manager = SocketManager(
            socketURL: baseURL,
            config: [
                .compress,
                .forceWebsockets(true),
                .reconnects(true),
                .reconnectWait(1),
                .reconnectWaitMax(10),
                .handleQueue(.main),
            ]
        )
        socket = manager.defaultSocket
        installHandlers()
    }

    func connect() {
        guard socket.status != .connected && socket.status != .connecting else { return }
        socket.connect(withPayload: ["token": token])
    }

    func disconnect() {
        socket.disconnect()
        isConnected = false
    }

    func join(_ conversationID: String) {
        socket.emit("conversation:join", conversationID)
    }

    func leave(_ conversationID: String) {
        socket.emit("conversation:leave", conversationID)
    }

    func send(_ content: String, conversationID: String, id: String) async throws -> Message {
        guard isConnected else { throw SocketError.notConnected }
        let payload: [String: Any] = ["id": id, "conversationId": conversationID, "content": content]

        return try await withCheckedThrowingContinuation { continuation in
            socket.emitWithAck("message:send", payload)
                .timingOut(after: 10) { [weak self] data in
                    guard let self else {
                        continuation.resume(throwing: SocketError.noResponse)
                        return
                    }
                    do {
                        guard let first = data.first,
                              !(first is SocketAckStatus) else {
                            throw SocketError.noResponse
                        }
                        let raw = try JSONSerialization.data(withJSONObject: first)
                        let response = try self.decoder.decode(SendAck.self, from: raw)
                        if let error = response.error { throw SocketError.server(error) }
                        guard let message = response.message else { throw SocketError.noResponse }
                        continuation.resume(returning: message)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
        }
    }

    private func installHandlers() {
        socket.on(clientEvent: .connect) { [weak self] _, _ in self?.isConnected = true }
        socket.on(clientEvent: .disconnect) { [weak self] _, _ in self?.isConnected = false }
        socket.on("connect_error") { [weak self] _, _ in self?.isConnected = false }

        socket.on("message:new") { [weak self] data, _ in
            guard let self, let message: Message = self.decodeFirst(data) else { return }
            self.onMessage?(message)
        }

        for event in ["conversation:created", "conversation:updated", "participant:added", "participant:removed"] {
            socket.on(event) { [weak self] _, _ in self?.onConversationChanged?() }
        }
    }

    private func decodeFirst<Value: Decodable>(_ data: [Any]) -> Value? {
        guard let first = data.first,
              JSONSerialization.isValidJSONObject(first),
              let raw = try? JSONSerialization.data(withJSONObject: first) else { return nil }
        return try? decoder.decode(Value.self, from: raw)
    }
}

private struct SendAck: Decodable {
    let message: Message?
    let error: String?
}

enum SocketError: LocalizedError {
    case notConnected
    case noResponse
    case server(String)

    var errorDescription: String? {
        switch self {
        case .notConnected: "Live connection is offline."
        case .noResponse: "OpenChat did not acknowledge the message."
        case let .server(message): message
        }
    }
}
