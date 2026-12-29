import Foundation

struct APIClient: Sendable {
    let openChatURL: URL
    let noosURL: URL
    let token: String?
    var session: URLSession = .shared

    static var production: APIClient {
        #if DEBUG && targetEnvironment(simulator)
        if let url = SimulatorFixture.url { return APIClient(openChatURL: url, noosURL: url, token: nil) }
        #endif
        let info = Bundle.main.infoDictionary ?? [:]
        let chat = (info["OpenChatBaseURL"] as? String).flatMap(URL.init(string:))
            ?? URL(string: "https://chat.globalbr.ai")!
        let noos = (info["NoosBaseURL"] as? String).flatMap(URL.init(string:))
            ?? URL(string: "https://globalbr.ai")!
        return APIClient(openChatURL: chat, noosURL: noos, token: nil)
    }

    func authenticated(with token: String) -> APIClient {
        APIClient(openChatURL: openChatURL, noosURL: noosURL, token: token, session: session)
    }

    func signIn(email: String, password: String) async throws -> AuthResponse {
        let body = try JSONEncoder().encode(NoosCredentials(email: email, password: password))
        let result: NoosAuthResponse = try await perform(
            baseURL: noosURL,
            path: "/api/auth/login",
            method: "POST",
            body: body,
            authenticated: false
        )
        return result.authResponse
    }

    func exchangeAppleIdentity(
        identityToken: String,
        givenName: String?,
        familyName: String?,
        email: String?
    ) async throws -> AuthResponse {
        let payload = AppleIdentityPayload(
            identityToken: identityToken,
            fullName: .init(givenName: givenName, familyName: familyName),
            email: email
        )
        return try await perform(
            path: "/api/auth/apple/idtoken-exchange",
            method: "POST",
            body: try JSONEncoder().encode(payload),
            authenticated: false
        )
    }

    func conversations() async throws -> [Conversation] {
        try await perform(path: "/api/chat/conversations")
    }

    func messages(conversationID: String) async throws -> MessagePage {
        try await perform(path: "/api/chat/conversations/\(conversationID)/messages")
    }

    /// `id` is the server's idempotency key: a retry with the same id never creates a second message.
    func sendMessage(_ content: String, conversationID: String, id: String) async throws -> Message {
        let body = try JSONEncoder().encode(SendMessagePayload(id: id, content: content))
        return try await perform(
            path: "/api/chat/conversations/\(conversationID)/messages",
            method: "POST",
            body: body
        )
    }

    func markRead(conversationID: String) async throws {
        let _: ReadResponse = try await perform(
            path: "/api/chat/conversations/\(conversationID)/read",
            method: "PATCH"
        )
    }

    private func perform<Response: Decodable>(
        baseURL: URL? = nil,
        path: String,
        method: String = "GET",
        body: Data? = nil,
        authenticated: Bool = true
    ) async throws -> Response {
        let root = baseURL ?? openChatURL
        guard let url = URL(string: path, relativeTo: root)?.absoluteURL else {
            throw APIError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if authenticated {
            guard let token else { throw APIError.notAuthenticated }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let serverMessage = (try? JSONDecoder().decode(ServerError.self, from: data).bestMessage)
                ?? String(data: data, encoding: .utf8)
            throw APIError.http(status: http.statusCode, message: serverMessage)
        }

        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw APIError.decoding(error)
        }
    }
}

enum APIError: LocalizedError {
    case invalidURL
    case invalidResponse
    case notAuthenticated
    case http(status: Int, message: String?)
    case decoding(Error)

    var errorDescription: String? {
        switch self {
        case .invalidURL: "The server URL is invalid."
        case .invalidResponse: "OpenChat returned an invalid response."
        case .notAuthenticated: "Please sign in again."
        case let .http(status, message):
            message?.isEmpty == false ? message : "OpenChat request failed (\(status))."
        case let .decoding(error): "OpenChat returned data this app could not read: \(error.localizedDescription)"
        }
    }
}

private struct NoosCredentials: Encodable { let email: String; let password: String }
private struct SendMessagePayload: Encodable { let id: String; let content: String }
private struct ReadResponse: Decodable { let ok: Bool }

private struct AppleIdentityPayload: Encodable {
    let identityToken: String
    let fullName: Name
    let email: String?

    struct Name: Encodable {
        let givenName: String?
        let familyName: String?
    }
}

private struct ServerError: Decodable {
    let error: String?
    let detail: String?

    var bestMessage: String? { error ?? detail }

    enum CodingKeys: String, CodingKey { case error, message }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        error = try values.decodeIfPresent(String.self, forKey: .error)
        detail = try values.decodeIfPresent(String.self, forKey: .message)
    }
}
