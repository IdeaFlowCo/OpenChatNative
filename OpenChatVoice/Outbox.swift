import Combine
import Foundation

/// A conversation as the person chose it. Keeps its label and account, so losing the people list changes neither.
struct VoiceChat: Codable, Hashable, Identifiable, Sendable {
    let person: VoiceRecipient
    let label: String
    /// Set only when the name alone does not say who this is.
    let distinction: String?
    let accountID: String
    var id: String { person.id }
}

extension VoiceDirectory {
    func chat(_ person: VoiceRecipient) -> VoiceChat {
        VoiceChat(person: person, label: label(person), distinction: distinction(person), accountID: accountID)
    }
}

/// Messages the person has confirmed, each with its own words and its own outcome. One is sent at a time.
/// Lives with the app, not with a screen, so leaving a conversation hides no result. Everything not known to be sent is also
/// in a private file, so that it is still there if the system stops the app. Nothing is ever sent from that file by itself.
@MainActor final class Outbox: ObservableObject {
    enum State: Codable, Equatable { case sending, sent(String), failed(VoiceFailure) }
    struct Item: Codable, Identifiable, Equatable {
        /// The iPhone also sends this as the message id, so trying the same words again keeps one copy.
        let id: String
        let chat: VoiceChat
        let words: String
        /// When the person said yes.
        let at: Date
        /// An earlier try with this id may have arrived.
        let isAgain: Bool
        var state: State
        /// The app was stopped during the send, so nobody here heard the answer.
        var wasCutShort = false
        var isSent: Bool { if case .sent = state { true } else { false } }
        /// It may have arrived. Everything else that failed certainly did not.
        var isDoubt: Bool {
            switch state { case .failed(.unconfirmed), .failed(.mayHaveArrived): true; default: false }
        }
        /// What the person may believe about these words now.
        var note: String { note(now: Date()) }
        func note(now: Date) -> String {
            if isDoubt, now >= at + VoiceMemory.sameMessage {
                return "I couldn't confirm that it arrived. That was more than 7 days ago. If you send it again, it counts as a new message."
            }
            return switch state {
            case .failed(.unconfirmed) where wasCutShort: "OpenChat closed before the answer came. It may already have been sent. If you send it again, OpenChat keeps only one copy."
            case .sending: "Sending…"
            case let .sent(words): words
            case .failed(.unconfirmed): "I couldn't confirm that it arrived. It may already have been sent. If you send it again, OpenChat keeps only one copy."
            case let .failed(.mayHaveArrived(reason)): "\(reason) This try did not go through, but an earlier one may have been sent. If you send it again, OpenChat keeps only one copy."
            case let .failed(failure): "Not sent. \(failure.reason)"
            }
        }
    }
    @Published private(set) var items: [Item] = []
    /// Words still being written, by conversation, so that leaving a conversation loses nothing.
    var drafts: [String: String] = [:]

    private let file: URL?, now: () -> Date
    /// False while the file is there and cannot be read, such as on a locked device. Then it is not written either.
    private var restored = false

    /// Without a file, in memory only.
    init(file: URL? = nil, now: @escaping () -> Date = Date.init) { self.file = file; self.now = now; restore() }
    static let standardFile = URL.applicationSupportDirectory.appendingPathComponent("openchat-confirmed.json")

    /// Brings back what was not settled when the app stopped. Call again when the app comes to the front.
    func restore() {
        guard !restored else { return }
        guard let file, FileManager.default.fileExists(atPath: file.path) else { restored = true; return }
        guard let data = try? Data(contentsOf: file) else { return }
        restored = true
        let saved = ((try? JSONDecoder().decode([Item].self, from: data)) ?? []).map { item in
            guard item.state == .sending else { return item }
            var item = item
            item.state = .failed(.unconfirmed); item.wasCutShort = true
            return item
        }
        items = saved.filter { old in !items.contains { $0.id == old.id } } + items
    }
    private func save() {
        restore()
        guard let file, restored else { return }
        let open = items.filter { !$0.isSent }
        if open.isEmpty { try? FileManager.default.removeItem(at: file) } else { try? PrivateFile.write(open, to: file, .readUnlocked) }
    }

    private var sending: Item? { items.first { $0.state == .sending } }
    /// Why nothing else can be sent now. Show it beside a Send button that is off.
    var wait: String? { sending.map { "Still sending your message to \($0.chat.label). You can send this one when that ends." } }
    func about(_ conversationID: String) -> [Item] { items.filter { $0.chat.id == conversationID } }

    /// Call after a yes. Nil means that nothing was taken, and the caller still has the words.
    @discardableResult
    func send(_ words: String, to chat: VoiceChat, _ work: @escaping @MainActor (Item) async throws -> String) -> Task<Void, Never>? {
        guard sending == nil else { return nil }
        let same = { (item: Item) in item.chat.id == chat.id && item.chat.accountID == chat.accountID && item.words == words }
        let now = now()
        // A doubt from more than seven days ago is another message. Everything else with these words is the same one.
        let earlier = items.first { same($0) && !$0.isSent && !($0.isDoubt && now >= $0.at + VoiceMemory.sameMessage) }
        let item = Item(id: earlier?.id ?? UUID().uuidString.lowercased(), chat: chat, words: words, at: now, isAgain: earlier?.isDoubt == true, state: .sending)
        items.removeAll { same($0) || $0.isSent } // A “Sent” line is about one message, so it goes when the next one starts.
        items.append(item)
        save() // Before anything leaves the device.
        return Task {
            let state: State
            do { state = .sent(try await work(item)) } catch {
                let failure = error as? VoiceFailure ?? .unconfirmed
                // A failure now says nothing about an earlier try.
                var after = item
                after.state = .failed(failure)
                state = item.isAgain && !after.isDoubt ? .failed(.mayHaveArrived(failure.reason)) : after.state
            }
            set(item.id, state)
        }
    }

    func remove(_ id: String) { items.removeAll { $0.id == id && $0.state != .sending }; save() }
    /// The person goes on to the next message.
    func clearSent() { items.removeAll(where: \.isSent) }
    /// Signed out: nobody else may read these words.
    func clear() { items = []; drafts = [:]; restored = true; save() }
    /// Another account is signed in.
    func keepOnly(accountID: String) {
        guard items.contains(where: { $0.chat.accountID != accountID }) else { return }
        items.removeAll { $0.chat.accountID != accountID }; drafts = [:]; save()
    }
    /// Another route found out that OpenChat has this one.
    func arrived(_ id: String, _ words: String) { if items.contains(where: { $0.id == id && $0.isDoubt }) { set(id, .sent(words)) } }

    private func set(_ id: String, _ state: State) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].state = state
        items[index].wasCutShort = false
        save()
    }
}
