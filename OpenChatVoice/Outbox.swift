import Combine
import Foundation

/// A conversation as the person chose it. Keeps its label and account, so losing the people list changes neither.
struct VoiceChat: Hashable, Identifiable, Sendable {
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
/// Lives with the app, not with a screen, so leaving a conversation hides no result. In memory only.
@MainActor final class Outbox: ObservableObject {
    enum State: Equatable { case sending, sent(String), failed(VoiceFailure) }
    struct Item: Identifiable, Equatable {
        /// The iPhone also sends this as the message id, so trying the same words again keeps one copy.
        let id: String
        let chat: VoiceChat
        let words: String
        var state: State
        var isSent: Bool { if case .sent = state { true } else { false } }
        /// It may have arrived. Everything else that failed certainly did not.
        var isDoubt: Bool {
            switch state { case .failed(.unconfirmed), .failed(.mayHaveArrived): true; default: false }
        }
        /// What the person may believe about these words now.
        var note: String {
            switch state {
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

    private var sending: Item? { items.first { $0.state == .sending } }
    /// Why nothing else can be sent now. Show it beside a Send button that is off.
    var wait: String? { sending.map { "Still sending your message to \($0.chat.label). You can send this one when that ends." } }
    func about(_ conversationID: String) -> [Item] { items.filter { $0.chat.id == conversationID } }

    /// Call after a yes. Nil means that nothing was taken, and the caller still has the words.
    @discardableResult
    func send(_ words: String, to chat: VoiceChat, _ work: @escaping @MainActor (Item) async throws -> String) -> Task<Void, Never>? {
        guard sending == nil else { return nil }
        let same = { (item: Item) in item.chat.id == chat.id && item.chat.accountID == chat.accountID && item.words == words }
        let earlier = items.first { same($0) && !$0.isSent }
        let item = Item(id: earlier?.id ?? UUID().uuidString.lowercased(), chat: chat, words: words, state: .sending)
        items.removeAll { same($0) || $0.isSent } // A “Sent” line is about one message, so it goes when the next one starts.
        items.append(item)
        return Task {
            let state: State
            do { state = .sent(try await work(item)) } catch {
                let failure = error as? VoiceFailure ?? .unconfirmed
                // A failure now says nothing about an earlier try.
                state = .failed(earlier?.isDoubt == true && !Item(id: "", chat: chat, words: "", state: .failed(failure)).isDoubt ? .mayHaveArrived(failure.reason) : failure)
            }
            set(item.id, state)
        }
    }

    func remove(_ id: String) { items.removeAll { $0.id == id && $0.state != .sending } }
    /// The person goes on to the next message.
    func clearSent() { items.removeAll(where: \.isSent) }
    func clear() { items = []; drafts = [:] }
    /// Another route found out that OpenChat has this one.
    func arrived(_ id: String, _ words: String) { if items.contains(where: { $0.id == id && $0.isDoubt }) { set(id, .sent(words)) } }

    private func set(_ id: String, _ state: State) {
        if let index = items.firstIndex(where: { $0.id == id }) { items[index].state = state }
    }
}
