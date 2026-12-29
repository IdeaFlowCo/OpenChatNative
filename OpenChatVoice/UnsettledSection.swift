import SwiftUI

/// Sends whose outcome is unknown, however old. Only OpenChat or the person can settle them.
struct UnsettledSection: View {
    /// Loaded by the screen that shows this: an empty section may never run a task of its own.
    let attempts: [VoiceMemory.Attempt]
    let directory: VoiceDirectory?
    let dismiss: ([String]) async -> Void

    private var names: String {
        let known = attempts.compactMap { attempt in directory?.recipients.first { $0.id == attempt.conversationID } }
        let labels = Set(known.compactMap { directory?.label($0) }).sorted()
        return labels.isEmpty ? "" : " To: " + labels.formatted(.list(type: .and)) + "."
    }
    var body: some View {
        if !attempts.isEmpty {
            Section {
                Text((attempts.count == 1 ? "1 message may already have been sent." : "\(attempts.count) messages may already have been sent.")
                    + names + " Check OpenChat. After you clear this, the same words count as a new message.").font(.footnote)
                Button("I checked. Clear this") {
                    let shown = attempts.map(\.id)
                    Task { await dismiss(shown) }
                }
            }
        }
    }
}
