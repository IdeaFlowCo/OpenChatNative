import Foundation
import Combine

@MainActor
final class SessionStore: ObservableObject {
    enum Phase: Equatable { case restoring, signedOut, signedIn }

    @Published private(set) var phase: Phase = .restoring
    @Published private(set) var currentUser: CurrentUser?
    @Published private(set) var conversations: [Conversation] = []
    @Published private(set) var conversationsLoading = false
    @Published private(set) var isLive = false
    @Published var errorMessage: String?

    private let baseClient = APIClient.production
    private var token: String?
    private var socket: ChatSocket?
    private var liveMessageHandler: ((Message) -> Void)?
    private var activeConversationID: String?

    var api: APIClient? {
        token.map { baseClient.authenticated(with: $0) }
    }

    func restore() async {
        guard phase == .restoring else { return }
        do {
            guard let stored = try KeychainStore.load() else {
                phase = .signedOut
                return
            }
            apply(stored)
            try await refreshConversations()
        } catch {
            try? KeychainStore.clear()
            reset()
        }
    }

    func signIn(email: String, password: String) async {
        await authenticate {
            try await self.baseClient.signIn(email: email, password: password)
        }
    }

    func signInWithApple(
        identityToken: String,
        givenName: String?,
        familyName: String?,
        email: String?
    ) async {
        await authenticate {
            try await self.baseClient.exchangeAppleIdentity(
                identityToken: identityToken,
                givenName: givenName,
                familyName: familyName,
                email: email
            )
        }
    }

    func signOut() {
        try? KeychainStore.clear()
        reset()
    }

    func refreshConversations() async throws {
        guard let api else { throw APIError.notAuthenticated }
        conversationsLoading = true
        defer { conversationsLoading = false }
        conversations = try await api.conversations().sorted { $0.sortDate > $1.sortDate }
    }

    func loadMessages(conversationID: String) async throws -> [Message] {
        guard let api else { throw APIError.notAuthenticated }
        async let page = api.messages(conversationID: conversationID)
        async let mark: Void = api.markRead(conversationID: conversationID)
        let result = try await page.messages
        _ = try? await mark
        return result
    }

    func joinConversation(_ id: String, onMessage: @escaping (Message) -> Void) {
        if let previous = activeConversationID { socket?.leave(previous) }
        activeConversationID = id
        liveMessageHandler = onMessage
        socket?.join(id)
    }

    func leaveConversation(_ id: String) {
        socket?.leave(id)
        if activeConversationID == id {
            activeConversationID = nil
            liveMessageHandler = nil
        }
    }

    func sendMessage(_ content: String, conversationID: String) async throws -> Message {
        let clean = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw SendError.empty }

        // One id for both routes, so a lost socket acknowledgement cannot become a second message.
        let id = UUID().uuidString.lowercased()
        if let socket, socket.isConnected {
            do { return try await socket.send(clean, conversationID: conversationID, id: id) }
            catch { /* REST remains a deliberate offline/reconnect fallback. */ }
        }
        guard let api else { throw APIError.notAuthenticated }
        return try await api.sendMessage(clean, conversationID: conversationID, id: id)
    }

    private func authenticate(_ operation: () async throws -> AuthResponse) async {
        errorMessage = nil
        do {
            let response = try await operation()
            let stored = StoredSession(token: response.token, user: response.currentUser)
            try KeychainStore.save(stored)
            apply(stored)
            try await refreshConversations()
        } catch {
            let message = error.localizedDescription
            try? KeychainStore.clear()
            reset()
            errorMessage = message
        }
    }

    private func apply(_ stored: StoredSession) {
        token = stored.token
        currentUser = stored.user
        phase = .signedIn

        let realtime = ChatSocket(baseURL: baseClient.openChatURL, token: stored.token)
        realtime.onMessage = { [weak self] message in
            guard let self else { return }
            self.updateConversation(with: message)
            if message.conversationId == self.activeConversationID {
                self.liveMessageHandler?(message)
            }
        }
        realtime.onConversationChanged = { [weak self] in
            Task { try? await self?.refreshConversations() }
        }
        realtime.$isConnected
            .assign(to: &$isLive)
        socket = realtime
        realtime.connect()
    }

    private func reset() {
        socket?.disconnect()
        socket = nil
        token = nil
        currentUser = nil
        conversations = []
        activeConversationID = nil
        liveMessageHandler = nil
        isLive = false
        phase = .signedOut
    }

    private func updateConversation(with message: Message) {
        guard let index = conversations.firstIndex(where: { $0.id == message.conversationId }) else {
            Task { try? await refreshConversations() }
            return
        }
        let existing = conversations[index]
        let updated = Conversation(
            id: existing.id,
            title: existing.title,
            type: existing.type,
            participants: existing.participants,
            lastMessage: message,
            lastMessagePreview: message.content,
            lastMessageAt: message.createdAt,
            updatedAt: existing.updatedAt,
            createdAt: existing.createdAt,
            unreadCount: existing.unreadCount,
            canPost: existing.canPost
        )
        conversations.remove(at: index)
        conversations.insert(updated, at: 0)
    }
}

enum SendError: LocalizedError {
    case empty
    var errorDescription: String? { "Write a message first." }
}
