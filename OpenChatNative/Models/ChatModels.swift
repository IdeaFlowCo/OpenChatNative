import Foundation

struct User: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let email: String?
    let name: String?
    let presenceStatus: String?
    let statusMessage: String?
    let lastSeenAt: String?
    let avatarUrl: String?
    let isBot: Bool?

    var displayName: String {
        let candidate = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let candidate, !candidate.isEmpty { return candidate }
        if let email, !email.isEmpty { return email }
        return "OpenChat user"
    }
}

struct CurrentUser: Codable, Hashable, Sendable {
    let id: String
    let email: String?
    let name: String?

    var displayName: String {
        let candidate = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let candidate, !candidate.isEmpty { return candidate }
        return email ?? "You"
    }
}

struct Participant: Codable, Hashable, Sendable {
    let user: User
    let role: String?
}

struct Conversation: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let title: String?
    let type: String
    let participants: [Participant]?
    let lastMessage: Message?
    let lastMessagePreview: String?
    let lastMessageAt: String?
    let updatedAt: String?
    let createdAt: String?
    var unreadCount: Int? = nil
    var canPost: Bool? = nil

    func displayTitle(currentUserID: String?) -> String {
        let explicit = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let explicit, !explicit.isEmpty { return explicit }

        let others = (participants ?? [])
            .map(\.user)
            .filter { $0.id != currentUserID }
            .map(\.displayName)

        if !others.isEmpty { return others.joined(separator: ", ") }
        return type == "group" ? "Group conversation" : "Conversation"
    }

    var previewText: String {
        if let content = lastMessage?.content, !content.isEmpty { return content }
        if let lastMessagePreview, !lastMessagePreview.isEmpty { return lastMessagePreview }
        return "No messages yet"
    }

    var sortDate: Date {
        ISO8601DateParser.date(from: lastMessageAt ?? updatedAt ?? createdAt) ?? .distantPast
    }
}

struct Message: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let content: String
    let senderId: String
    let conversationId: String
    let messageType: String?
    let createdAt: String
    let editedAt: String?
    let deletedAt: String?
    let sender: User?

    var date: Date? { ISO8601DateParser.date(from: createdAt) }
}

struct MessagePage: Codable, Sendable {
    let messages: [Message]
    let hasMore: Bool
}

struct AuthResponse: Codable, Sendable {
    let token: String
    let user: AuthUser

    struct AuthUser: Codable, Sendable {
        let id: String
        let email: String?
        let name: String?
    }

    var currentUser: CurrentUser {
        CurrentUser(id: user.id, email: user.email, name: user.name)
    }
}

struct NoosAuthResponse: Codable, Sendable {
    let accessToken: String
    let user: AuthResponse.AuthUser

    var authResponse: AuthResponse {
        AuthResponse(token: accessToken, user: user)
    }
}

enum ISO8601DateParser {
    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let standard = ISO8601DateFormatter()

    static func date(from value: String?) -> Date? {
        guard let value else { return nil }
        return fractional.date(from: value) ?? standard.date(from: value)
    }
}
