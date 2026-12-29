import CryptoKit
import Foundation

/// Survives a relaunch between a lost acknowledgement and the person saying it again.
/// Holds a digest of the words, never the words.
actor VoiceMemory {
    struct Attempt: Codable, Equatable { let id: String; let key: String; let at: Date }
    struct Heard: Codable, Equatable { let accountID: String; let conversationIDs: [String]; let at: Date }
    private struct State: Codable { var attempts: [Attempt] = []; var heard: Heard? }

    static let window: TimeInterval = 600
    private let url: URL
    private var state: State

    init(url: URL) {
        self.url = url
        state = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
    }

    static func standard() -> VoiceMemory {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return VoiceMemory(url: folder.appendingPathComponent("openchat-voice.json"))
    }

    /// Reserves an id before anything leaves the device. An unresolved identical send gets its original id back.
    func reserve(accountID: String, conversationID: String, text: String, now: Date) throws -> (id: String, isRepeat: Bool) {
        let key = Self.digest([accountID, conversationID, text])
        state.attempts.removeAll { now.timeIntervalSince($0.at) > Self.window }
        if let earlier = state.attempts.first(where: { $0.key == key }) { return (earlier.id, true) }
        let attempt = Attempt(id: UUID().uuidString.lowercased(), key: key, at: now)
        state.attempts.append(attempt)
        do { try save() } catch {
            state.attempts.removeAll { $0.id == attempt.id }
            throw VoiceFailure.storage
        }
        return (attempt.id, false)
    }

    /// Settled: arrived, or definitely refused. The same words may now be a new message.
    func settle(_ id: String) {
        state.attempts.removeAll { $0.id == id }
        try? save()
    }

    func remember(_ heard: Heard?) { state.heard = heard; try? save() }

    func heard(accountID: String, now: Date) -> [String] {
        guard let heard = state.heard, heard.accountID == accountID,
              now.timeIntervalSince(heard.at) <= Self.window else { return [] }
        return heard.conversationIDs
    }

    private func save() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var options: Data.WritingOptions = [.atomic]
        #if !os(macOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try JSONEncoder().encode(state).write(to: url, options: options)
    }

    private static func digest(_ parts: [String]) -> String {
        let joined = parts.map { "\($0.utf8.count):\($0)" }.joined()
        return SHA256.hash(data: Data(joined.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
