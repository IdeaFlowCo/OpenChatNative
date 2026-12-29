import Foundation

/// iPhone and Watch exchange these. No token crosses the link.
enum WireRequest: Codable, Equatable {
    case directory
    case recent(conversationID: String, accountID: String, limit: Int)
    case send(VoiceSend)
    case markRead(conversationID: String, accountID: String)
}

enum WireReply: Codable, Equatable {
    case directory(VoiceDirectory)
    case messages([VoiceMessage])
    case done
    case failed(VoiceFailure)
}

/// Whether the Watch may act through an iPhone that is locked, for example in a pocket.
/// Off until Jacob decides otherwise.
enum LockPolicy {
    static let key = "voice.allowWhilePhoneLocked"
    static func permits(phoneUnlocked: Bool, allowWhileLocked: Bool) -> Bool { phoneUnlocked || allowWhileLocked }
}

/// Runs a Watch request against the iPhone's gateway.
struct WireResponder: Sendable {
    let gateway: any VoiceGateway
    let permitted: @Sendable () async -> Bool

    func answer(_ request: WireRequest) async -> WireReply {
        guard await permitted() else { return .failed(.phoneLocked) }
        do {
            switch request {
            case .directory: return .directory(try await gateway.directory())
            case let .recent(conversation, account, limit):
                return .messages(try await gateway.recent(conversationID: conversation, accountID: account, limit: limit))
            case let .send(request): try await gateway.send(request); return .done
            case let .markRead(conversation, account):
                try await gateway.markRead(conversationID: conversation, accountID: account); return .done
            }
        } catch { return .failed(error as? VoiceFailure ?? .unconfirmed) }
    }
}

enum BuildInfo {
    private static func value(_ key: String) -> String {
        let text = Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
        return text.isEmpty ? "not stamped" : text
    }
    static var version: String { value("CFBundleShortVersionString") }
    static var number: String { value("CFBundleVersion") }
    static var built: String { value("OCBuildTimeUTC") }
    static var source: String { value("OCSourceRevision") }
    static var channel: String { value("OCChannel") }
    static let latestChange = "A message whose answer was lost is never sent twice. Hands-free Watch sending is a test, off by default"
}
