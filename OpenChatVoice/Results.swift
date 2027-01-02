import Foundation

/// What became of the messages, one short line each. The Watch shows the first line in a row of fixed height above the
/// people, so that news never moves a person under a finger. The whole story is one tap away.
struct ResultLine: Equatable, Sendable {
    let text: String
    /// Something the person may have to act on.
    var isTrouble = false

    /// Newest first. Each message once, except that one line covers all the doubts.
    static func all(said: String?, items: [Outbox.Item], cards: [HandsFreeStore.Card], doubts: [VoiceMemory.Attempt], directory: VoiceDirectory?) -> [ResultLine] {
        var lines: [ResultLine] = []
        func addDoubts() {
            guard !doubts.isEmpty else { return }
            let names = VoiceMemory.Attempt.names(doubts, directory)
            let line = ResultLine(text: doubts.count == 1 ? "Not confirmed: 1 message\(names.first.map { " to \($0)" } ?? "")." : "Not confirmed: \(doubts.count) messages.", isTrouble: true)
            if !lines.contains(line) { lines.append(line) }
        }
        if let said { lines.append(ResultLine(text: said)) }
        for item in items.reversed() {
            switch item.state {
            case .sending: lines.append(ResultLine(text: "Sending to \(item.chat.label)…"))
            case let .sent(words): lines.append(ResultLine(text: words))
            case .failed where item.isDoubt: addDoubts()
            case .failed: lines.append(ResultLine(text: "Not sent to \(item.chat.label). Tap to see why.", isTrouble: true))
            }
        }
        addDoubts()
        for card in cards { if let brief = card.brief { lines.append(brief) } }
        return lines
    }
}

extension VoiceMemory.Attempt {
    /// Who the doubts are about, as far as the list knows them.
    static func names(_ attempts: [Self], _ directory: VoiceDirectory?) -> [String] {
        let known = attempts.compactMap { attempt in directory?.recipients.first { $0.id == attempt.conversationID } }
        return Set(known.compactMap { directory?.label($0) }).sorted()
    }
}
