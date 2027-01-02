import SwiftUI

/// Sends whose outcome is unknown, however old. Only OpenChat or the person can settle them.
struct UnsettledSection: View {
    /// Loaded by the screen that shows this: an empty section may never run a task of its own.
    let attempts: [VoiceMemory.Attempt]
    let directory: VoiceDirectory?
    let dismiss: ([String]) async -> Void

    private var names: String {
        let labels = VoiceMemory.Attempt.names(attempts, directory)
        return labels.isEmpty ? "" : " To: " + labels.formatted(.list(type: .and)) + "."
    }
    var body: some View {
        if !attempts.isEmpty {
            Section {
                Text((attempts.count == 1 ? "1 message may already have been sent." : "\(attempts.count) messages may already have been sent.")
                    + names + " Check OpenChat. After you clear this, or after 7 days, the same words count as a new message.").font(.footnote)
                Button("I checked. Clear this") {
                    let shown = attempts.map(\.id)
                    Task { await dismiss(shown) }
                }
            }
        }
    }
}
