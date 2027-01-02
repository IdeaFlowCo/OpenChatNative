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

    /// What the person sent from a chat, until it is in the timeline. Outlives the chat's screen.
    let outbox = Outbox(file: Outbox.standardFile)
    /// Why the conversations could not be loaded at launch. Still signed in.
    @Published private(set) var listProblem: String?
    private var watching: AnyCancellable?
    private let baseClient = APIClient.production
    private var token: String?
    private var socket: ChatSocket?
    private var liveMessageHandler: ((Message) -> Void)?
    private var activeConversationID: String?

    init() { watching = outbox.objectWillChange.sink { [weak self] in self?.objectWillChange.send() } }

    var api: APIClient? {
        token.map { baseClient.authenticated(with: $0) }
    }

    func restore() async {
        guard phase == .restoring else { return }
        outbox.restore()
        do {
            guard let stored = try KeychainStore.load() else {
                reset()
                return
            }
            outbox.keepOnly(accountID: stored.user.id)
            apply(stored)
            // Only OpenChat can end a session. Opening the app offline must not sign out, which would erase unsent words.
            do { try await refreshConversations() } catch let APIError.http(status, message) where status == 401 {
                throw APIError.http(status: status, message: message)
            } catch { listProblem = error.localizedDescription }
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
        listProblem = nil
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

    /// One id for both routes and for every later try, so a lost answer cannot become a second message.
    func sendMessage(_ content: String, conversationID: String, accountID: String, id: String) async throws -> Message {
        var tried = false
        if let socket, socket.isConnected, currentUser?.id == accountID {
            do { return try await socket.send(content, conversationID: conversationID, id: id) }
            catch SocketError.notConnected { }
            catch { tried = true } // REST remains a deliberate offline/reconnect fallback.
        }
        do {
            guard let api else { throw VoiceFailure.signedOut }
            guard currentUser?.id == accountID else { throw VoiceFailure.accountChanged }
            return try await api.sendMessage(content, conversationID: conversationID, id: id)
        } catch {
            let failure = PhoneVoiceGateway.sendFailure(error)
            // The live connection may have delivered it, whatever went wrong after that.
            throw tried && failure != .unconfirmed ? VoiceFailure.mayHaveArrived(failure.reason) : failure
        }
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
            self.outbox.arrived(message.id, "Sent.")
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
        listProblem = nil
        activeConversationID = nil
        liveMessageHandler = nil
        isLive = false
        outbox.clear()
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
