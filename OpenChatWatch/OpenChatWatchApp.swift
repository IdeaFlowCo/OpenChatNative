import SwiftUI
import UserNotifications

@main struct OpenChatWatchApp: App {
    @StateObject private var model: WatchModel

    @MainActor init() {
        VoiceRuntime.messenger = VoiceMessenger(gateway: WatchGateway.shared, memory: .standard())
        let model = WatchModel()
        _model = StateObject(wrappedValue: model)
        VoiceRuntime.review = { model.draft = $0 }
        VoiceRuntime.queueChanged = { Task { await model.lookAtQueue() } }
        Task { await VoiceRuntime.messenger.memory.afterEveryTry { Task { await model.lookAtQueue() } } }
        VoiceRuntime.said = { model.said = $0; Task { await model.refresh() } }
    }
    var body: some Scene {
        WindowGroup { ChatsView().environmentObject(model) }
            .backgroundTask(.watchConnectivity) { await WatchGateway.shared.settle() }
    }
}

@MainActor final class WatchModel: ObservableObject {
    @Published var directory: VoiceDirectory?
    @Published var problem: String?
    @Published var said: String?
    @Published var draft: VoiceDraft?
    @Published var loading = false
    @Published var queued: String?
    @Published var unsettled: [VoiceMemory.Attempt] = []

    func lookAtQueue() async {
        unsettled = await HandsFreeStore.shared.doubts(now: Date(), VoiceRuntime.messenger.memory)
        queued = await HandsFreeStore.shared.status(now: Date(), memory: VoiceRuntime.messenger.memory)
        await WatchGateway.shared.takeNames()
        if (try? await HandsFreeStore.shared.names()) != nil {
            VoiceRuntime.refreshSpokenNames()
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        }
    }

    func refresh() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            directory = try await VoiceRuntime.messenger.directory()
            problem = nil
            VoiceRuntime.refreshSpokenNames()
        } catch {
            directory = nil
            problem = error.localizedDescription
        }
        unsettled = await HandsFreeStore.shared.doubts(now: Date(), VoiceRuntime.messenger.memory)
    }
}

struct ChatsView: View {
    @EnvironmentObject private var model: WatchModel
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            List {
                if let said = model.said {
                    Button { model.said = nil } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Siri").font(.caption2).foregroundStyle(.secondary)
                            Text(said).font(.footnote)
                        }
                    }.accessibilityHint("Dismisses this result")
                }
                if let queued = model.queued {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Hands-free").font(.caption2).foregroundStyle(.secondary)
                        Text(queued).font(.footnote)
                    }
                }
                UnsettledSection(attempts: model.unsettled, directory: model.directory) {
                    await HandsFreeStore.shared.dismiss($0, now: Date(), VoiceRuntime.messenger.memory)
                    await model.lookAtQueue()
                }
                if let directory = model.directory {
                    ForEach(directory.recipients) { person in
                        NavigationLink(value: person) {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(person.name).font(.headline).lineLimit(1)
                                    if directory.namesakes(of: person).count > 1, let detail = person.detail {
                                        Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                Spacer()
                                if person.unread > 0 {
                                    Text("\(person.unread)").font(.caption.bold()).padding(.horizontal, 7).padding(.vertical, 2)
                                        .background(.blue, in: .capsule)
                                        .accessibilityLabel("\(person.unread) unread")
                                }
                            }
                        }
                    }
                    if directory.recipients.isEmpty { Text("No conversations yet.") }
                } else if let problem = model.problem {
                    Label(problem, systemImage: "iphone.slash").font(.footnote)
                } else {
                    ProgressView()
                }
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                NavigationLink { AboutView(account: model.directory?.accountName) } label: {
                    Text("OpenChat \(BuildInfo.version) (\(BuildInfo.number))").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .privacySensitive()
            .sheet(item: $model.draft) { DraftReview(draft: $0) }
            .navigationTitle("OpenChat")
            .navigationDestination(for: VoiceRecipient.self) { ThreadView(person: $0) }
        }
        .task { await model.refresh() }
        .task(id: phase) { if phase == .active { await model.lookAtQueue() } }
    }
}

/// Asks who, if the name fits several people, then reads the person and the words aloud.
/// Closing it any other way than Send sends nothing.
struct DraftReview: View {
    @EnvironmentObject private var model: WatchModel
    @Environment(\.dismiss) private var dismiss
    let draft: VoiceDraft
    @State private var person: VoiceRecipient?
    @State private var answered = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let person {
                    Text("Send to").font(.caption2).foregroundStyle(.secondary)
                    Text(draft.directory.label(person)).font(.headline)
                    Text(draft.text).font(.body)
                    Button("Send", systemImage: "paperplane.fill") { send(to: person) }.tint(.blue)
                    Button("Don't send", role: .cancel) { dismiss() }
                } else {
                    Text("Who should get it?").font(.headline)
                    ForEach(draft.people) { one in
                        Button { choose(one) } label: {
                            VStack(alignment: .leading) {
                                Text(one.name)
                                if let detail = one.detail { Text(detail).font(.caption2).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
            }.privacySensitive()
        }
        .onAppear { if draft.people.count == 1 { choose(draft.people[0]) } else { ReadAloud.shared.say("Who should get it?") } }
        .onDisappear {
            ReadAloud.shared.stop()
            if !answered { Task { model.said = await VoiceRuntime.messenger.cancelled() } }
        }
    }
    private func choose(_ one: VoiceRecipient) {
        person = one
        ReadAloud.shared.say(VoiceMessenger.confirmation(label: draft.directory.label(one), text: draft.text))
    }
    private func send(to person: VoiceRecipient) {
        guard !answered else { return }
        answered = true
        model.said = "Sending…"
        dismiss()
        Task {
            do {
                model.said = try await VoiceRuntime.messenger.sendConfirmed(draft.text, to: person, accountID: draft.directory.accountID)
                    .spoken(draft.directory.label(person))
            } catch { model.said = error.localizedDescription }
            await model.refresh()
        }
    }
}

struct ThreadView: View {
    @EnvironmentObject private var model: WatchModel
    let person: VoiceRecipient
    @State private var messages: [VoiceMessage] = []
    @State private var draft = ""
    @State private var review: String?
    @State private var note: String?
    @State private var noteIsGood = false
    @State private var busy = false

    private var label: String { model.directory?.label(person) ?? person.name }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(messages) { message in
                        let mine = message.senderID == model.directory?.accountID
                        VStack(alignment: .leading, spacing: 1) {
                            if !mine && person.isGroup { Text(message.senderName).font(.caption2).foregroundStyle(.secondary) }
                            Text(message.text.isEmpty ? "Attachment" : message.text).font(.footnote)
                        }
                        .padding(8)
                        .background(mine ? Color.blue.opacity(0.55) : Color.gray.opacity(0.3), in: .rect(cornerRadius: 12))
                        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
                    }
                    if let note { Text(note).font(.caption2).foregroundStyle(noteIsGood ? .green : .orange) }
                    if busy { ProgressView() }
                    if person.canPost {
                        TextField("Dictate a message", text: $draft).id("compose")
                            .onSubmit { review = VoiceSend.clean(draft) }
                        Button("Review") { review = VoiceSend.clean(draft) }
                            .disabled(busy || VoiceSend.clean(draft) == nil)
                    }
                    if person.unread > 0 { Button("Mark read") { Task { await markRead() } }.disabled(busy) }
                }
            }
            .onChange(of: messages) { proxy.scrollTo("compose", anchor: .bottom) }
        }
        .privacySensitive()
        .navigationTitle(label)
        .task { await load() }
        .sheet(item: Binding(get: { review.map(Review.init) }, set: { review = $0?.text })) { frozen in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Send to").font(.caption2).foregroundStyle(.secondary)
                    Text(label).font(.headline)
                    Text(frozen.text).font(.body)
                    Button("Send", systemImage: "paperplane.fill") {
                        review = nil
                        Task { await send(frozen.text) }
                    }.tint(.blue)
                }.privacySensitive()
            }
        }
    }

    private struct Review: Identifiable { let text: String; var id: String { text } }

    private func load() async {
        guard let account = model.directory?.accountID else { return }
        do { messages = try await VoiceRuntime.messenger.gateway.recent(conversationID: person.id, accountID: account, limit: 10) }
        catch { note = await VoiceRuntime.messenger.honest(error).localizedDescription; noteIsGood = false }
    }

    private func send(_ text: String) async {
        guard !busy, let account = model.directory?.accountID else { return }
        busy = true
        defer { busy = false }
        do {
            note = try await VoiceRuntime.messenger.sendConfirmed(text, to: person, accountID: account).spoken(label)
            draft = ""
            noteIsGood = true
            await load()
        } catch { note = error.localizedDescription; noteIsGood = false }
    }

    private func markRead() async {
        guard let account = model.directory?.accountID else { return }
        do {
            try await VoiceRuntime.messenger.gateway.markRead(conversationID: person.id, accountID: account)
            await model.refresh()
        } catch { note = error.localizedDescription; noteIsGood = false }
    }
}

struct AboutView: View {
    let account: String?
    var body: some View {
        List {
            LabeledContent("Account", value: account ?? "Not connected")
            Text("To switch accounts or sign out, use OpenChat on your iPhone.").font(.caption2)
            LabeledContent("Version", value: "\(BuildInfo.version) (\(BuildInfo.number))")
            LabeledContent("Built (UTC)", value: BuildInfo.built)
            LabeledContent("Source", value: BuildInfo.source)
            LabeledContent("Channel", value: BuildInfo.channel)
            LabeledContent("Latest change", value: BuildInfo.latestChange)
        }.font(.caption2).navigationTitle("About")
    }
}
