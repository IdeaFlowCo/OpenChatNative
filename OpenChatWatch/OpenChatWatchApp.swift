import Combine
import SwiftUI
import UserNotifications
import WatchKit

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

@MainActor final class WatchModel: PeopleList {
    @Published var said: String?
    @Published var draft: VoiceDraft?
    /// What became of the hands-free messages.
    @Published var cards: [HandsFreeStore.Card] = []
    @Published var unsettled: [VoiceMemory.Attempt] = []
    let outbox: Outbox
    private var asking = false, watching: AnyCancellable?

    init() {
        let outbox = Outbox(file: Outbox.standardFile)
        self.outbox = outbox
        super.init {
            // The iPhone decides who is signed in. Words of anyone else leave this Watch.
            do {
                let directory = try await VoiceRuntime.messenger.gateway.directory()
                outbox.keepOnly(accountID: directory.accountID)
                await HandsFreeStore.shared.forgetWords(except: directory.accountID)
                return directory
            } catch VoiceFailure.signedOut {
                outbox.clear()
                await HandsFreeStore.shared.forgetWords(except: nil)
                throw VoiceFailure.signedOut
            }
        }
        watching = outbox.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    /// Call after a yes. False if nothing was taken: the caller still has the words.
    func send(_ words: String, to chat: VoiceChat) -> Bool {
        let taken = outbox.send(words, to: chat) {
            try await VoiceRuntime.messenger.sendConfirmed($0.words, to: chat.person, accountID: chat.accountID, id: $0.id, again: $0.isAgain).spoken(chat.label)
        } != nil
        if taken { said = nil }
        return taken
    }

    func lookAtQueue() async {
        let memory = VoiceRuntime.messenger.memory
        // A hands-free answer can settle a doubt that a screen still shows.
        // After a stop in the middle of a send, a missing record proves nothing.
        for item in outbox.items where item.isDoubt && !item.wasCutShort {
            if await !memory.isUnsettled(accountID: item.chat.accountID, conversationID: item.chat.id, text: item.words, id: item.id) {
                outbox.arrived(item.id, VoiceMessenger.Delivery.once.spoken(item.chat.label))
            }
        }
        await showDoubts()
        let cards = await HandsFreeStore.shared.cards(now: Date(), memory: memory)
        if cards != self.cards { self.cards = cards }
        await WatchGateway.shared.takeNames()
        if (try? await HandsFreeStore.shared.names()) != nil { VoiceRuntime.refreshSpokenNames() }
    }

    /// Everything in doubt: the record of ids, and words whose record never got written before the app was stopped.
    private func showDoubts() async {
        let memory = VoiceRuntime.messenger.memory
        var doubts = await HandsFreeStore.shared.doubts(now: Date(), memory)
        for item in outbox.items where item.isDoubt && item.wasCutShort {
            if await !memory.isUnsettled(accountID: item.chat.accountID, conversationID: item.chat.id, text: item.words, id: item.id) {
                doubts.append(.init(id: item.id, key: "", at: item.at, conversationID: item.chat.id))
            }
        }
        if doubts != unsettled { unsettled = doubts }
    }

    /// The person looked in OpenChat.
    func clearDoubts(_ ids: [String]) async {
        let memory = VoiceRuntime.messenger.memory
        for item in outbox.items where item.isDoubt {
            let id = await memory.unsettledID(accountID: item.chat.accountID, conversationID: item.chat.id, text: item.words)
            if ids.contains(item.id) || id.map(ids.contains) == true { outbox.remove(item.id) }
        }
        await HandsFreeStore.shared.dismiss(ids, now: Date(), memory)
        await lookAtQueue()
    }
    func clearCard(_ id: String) async {
        await HandsFreeStore.shared.clear(id, VoiceRuntime.messenger.memory)
        await lookAtQueue()
    }

    var results: [ResultLine] { ResultLine.all(said: said, items: outbox.items, cards: cards, doubts: unsettled, directory: directory) }

    override func becameActive() async {
        outbox.restore()
        await super.becameActive()
        await askToNotify()
    }

    override func refresh() async {
        await super.refresh()
        await showDoubts()
        if directory != nil { VoiceRuntime.refreshSpokenNames() }
    }

    /// Only hands-free sending needs notices. The question covers the app, and the link to the iPhone is down for
    /// as long as it stays, so it waits until the people are on the screen. Any answer leaves them there.
    private func askToNotify() async {
        guard directory != nil, !asking else { return }
        asking = true
        defer { asking = false }
        await WatchGateway.shared.takeNames()
        let center = UNUserNotificationCenter.current()
        guard (try? await HandsFreeStore.shared.names()) != nil,
              await center.notificationSettings().authorizationStatus == .notDetermined else { return }
        try? await Task.sleep(for: .seconds(1)) // Time to see the list.
        guard directory != nil, !loading, draft == nil, WKApplication.shared().applicationState == .active else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }
}

struct ChatsView: View {
    @EnvironmentObject private var model: WatchModel
    @Environment(\.scenePhase) private var phase
    @State private var listShows = true
    @State private var showsResults = false

    var body: some View {
        NavigationStack {
            List {
                NewsRow(showsResults: $showsResults)
                if let directory = model.directory {
                    ForEach(directory.recipients) { person in
                        NavigationLink(value: directory.chat(person)) {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(person.name).font(.headline).lineLimit(2)
                                    if let detail = directory.distinction(person) {
                                        Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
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
            .onAppear { listShows = true }
            .onDisappear { listShows = false }
            .navigationTitle("OpenChat")
            .navigationDestination(for: VoiceChat.self) { ThreadView(chat: $0) }
            .navigationDestination(isPresented: $showsResults) { ResultsView() }
        }
        .sheet(item: $model.draft) { DraftReview(draft: $0).id($0.id) }
        .onChange(of: listShows && phase == .active, initial: true) { model.isOnScreen = listShows && phase == .active }
        // Not tied to the view's own task, which would stop a load halfway when the screen goes dark.
        .onChange(of: phase, initial: true) {
            guard phase == .active else { return }
            Task { await model.lookAtQueue() }
            Task { await model.becameActive() }
        }
    }
}

extension Date {
    /// “14:02”, or with the day if that was not today.
    var short: String { formatted(date: Calendar.current.isDateInToday(self) ? .omitted : .abbreviated, time: .shortened) }
}

/// Always there and always equally high, so news never moves the people below it.
struct NewsRow: View {
    @EnvironmentObject private var model: WatchModel
    @Binding var showsResults: Bool

    var body: some View {
        let lines = model.results, old = model.directory == nil ? nil : model.oldSince
        let text = lines.first?.text ?? old.map { "List from \($0.short). Tap to refresh." } ?? "News about your messages shows here."
        Button { if !lines.isEmpty { showsResults = true } else if old != nil { Task { await model.refresh() } } } label: {
            HStack(spacing: 4) {
                Text(text).font(.caption2).lineLimit(2, reservesSpace: true)
                    .foregroundStyle(lines.first?.isTrouble == true ? .orange : lines.isEmpty ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if lines.count > 1 {
                    Text("+\(lines.count - 1)").font(.caption2.bold())
                        .foregroundStyle(lines.dropFirst().contains(where: \.isTrouble) ? .orange : .secondary)
                        .accessibilityLabel("and \(lines.count - 1) more")
                }
            }
        }
        .accessibilityIdentifier("news")
    }
}

/// What became of every message, in full.
struct ResultsView: View {
    @EnvironmentObject private var model: WatchModel

    var body: some View {
        List {
            if let said = model.said {
                Button { model.said = nil } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Siri").font(.caption2).foregroundStyle(.secondary)
                        Text(said).font(.footnote)
                    }
                }.accessibilityHint("Dismisses this result")
            }
            ForEach(model.outbox.items.reversed()) { SentRow(item: $0) }
            ForEach(model.cards) { card in
                let text = VStack(alignment: .leading, spacing: 2) {
                    Text("Hands-free, \(card.at.short)").font(.caption2).foregroundStyle(.secondary)
                    if let words = card.words { Text("“\(words)”").font(.footnote) }
                    Text(card.text).font(.footnote)
                    if card.canClear { Text("Tap to clear").font(.caption2).foregroundStyle(.secondary) }
                }
                if card.canClear { Button { Task { await model.clearCard(card.id) } } label: { text } } else { text }
            }
            UnsettledSection(attempts: model.unsettled, directory: model.directory) { await model.clearDoubts($0) }
            if model.results.isEmpty { Text("Nothing to report.").font(.footnote) }
        }
        .privacySensitive()
        .navigationTitle("Messages")
    }
}

/// A message the person confirmed, with its own words and its own outcome.
struct SentRow: View {
    @EnvironmentObject private var model: WatchModel
    let item: Outbox.Item

    var body: some View {
        switch item.state {
        case .sending: content
        case .sent: Button { model.outbox.remove(item.id) } label: { content }.accessibilityHint("Dismisses this result")
        case .failed:
            Button { model.draft = VoiceDraft(people: [item.chat], text: item.words) } label: { content }
                .accessibilityHint("Shows it again, to send it")
                .swipeActions { if !item.isDoubt { Button("Delete", systemImage: "trash", role: .destructive) { model.outbox.remove(item.id) } } }
        }
    }
    private var content: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("To \(item.chat.label), \(item.at.short)").font(.caption2).foregroundStyle(.secondary)
            Text(item.words).font(.footnote).lineLimit(3)
            Text(item.note).font(.caption2).foregroundStyle(item.tint)
            if case .failed = item.state { Text("Tap to try again").font(.caption2).foregroundStyle(.secondary) }
        }
    }
}

extension Outbox.Item {
    var tint: Color {
        switch state { case .sending: .secondary; case .sent: .green; case .failed: .orange }
    }
}

/// The person and the words, and the only Send button. Off while another message is being sent, and says so.
struct ReviewCard: View {
    @EnvironmentObject private var model: WatchModel
    let chat: VoiceChat
    let words: String
    /// Called once the message is taken.
    let sent: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Send to").font(.caption2).foregroundStyle(.secondary)
            Text(chat.label).font(.headline)
            Text(words).font(.body)
            if let wait = model.outbox.wait { Text(wait).font(.caption2).foregroundStyle(.orange) }
            Button("Send", systemImage: "paperplane.fill") { if model.send(words, to: chat) { sent() } }
                .tint(.blue).disabled(model.outbox.wait != nil)
        }
    }
}

/// Asks who, if the name fits several people, then reads the person and the words aloud.
/// Closing it any other way than Send sends nothing.
struct DraftReview: View {
    @EnvironmentObject private var model: WatchModel
    @Environment(\.dismiss) private var dismiss
    let draft: VoiceDraft
    @State private var chosen: VoiceChat?
    @State private var answered = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let chosen {
                    ReviewCard(chat: chosen, words: draft.text) { answered = true; dismiss() }
                    Button("Don't send", role: .cancel) { dismiss() }
                } else {
                    Text("Who should get it?").font(.headline)
                    ForEach(draft.people) { one in
                        Button { choose(one) } label: {
                            VStack(alignment: .leading) {
                                Text(one.person.name)
                                if let detail = one.distinction ?? one.person.detail { Text(detail).font(.caption2).foregroundStyle(.secondary) }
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
    private func choose(_ one: VoiceChat) {
        chosen = one
        ReadAloud.shared.say(VoiceMessenger.confirmation(label: one.label, text: draft.text))
    }
}

struct ThreadView: View {
    @EnvironmentObject private var model: WatchModel
    /// As it was chosen, so losing the people list changes neither the label nor the account.
    let chat: VoiceChat
    @State private var messages: [VoiceMessage] = []
    @State private var draft = ""
    @State private var review: Review?
    /// Why the messages could not be read or marked. Never about a send.
    @State private var problem: String?
    @State private var busy = false

    private var person: VoiceRecipient { chat.person }
    private var outcomes: [Outbox.Item] { model.outbox.about(chat.id) }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(messages) { message in
                        let mine = message.senderID == chat.accountID
                        VStack(alignment: .leading, spacing: 1) {
                            if !mine && person.isGroup { Text(message.senderName).font(.caption2).foregroundStyle(.secondary) }
                            Text(message.text.isEmpty ? "Attachment" : message.text).font(.footnote)
                        }
                        .padding(8)
                        .background(mine ? Color.blue.opacity(0.55) : Color.gray.opacity(0.3), in: .rect(cornerRadius: 12))
                        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
                    }
                    if let problem { Text(problem).font(.caption2).foregroundStyle(.orange) }
                    ForEach(outcomes) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.words).font(.footnote)
                            Text(item.note).font(.caption2).foregroundStyle(item.tint)
                            if case .failed = item.state {
                                Button(item.isDoubt ? "Send it again" : "Try again") { review = Review(text: item.words) }
                                // A doubt is cleared in the list, after a look in OpenChat.
                                if !item.isDoubt { Button("Delete", role: .destructive) { model.outbox.remove(item.id) } }
                            }
                        }
                        .padding(8)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(item.tint.opacity(0.6)))
                    }
                    if busy { ProgressView() }
                    if person.canPost {
                        TextField("Dictate a message", text: $draft).id("compose").onSubmit { look() }
                        Button("Review") { look() }.disabled(VoiceSend.clean(draft) == nil)
                    }
                    if model.directory == nil, !model.loading {
                        Text("Your people list is not loaded. \(model.problem ?? "")").font(.caption2).foregroundStyle(.orange)
                        Button("Load people", systemImage: "arrow.clockwise") { Task { await model.refresh(); await load() } }
                    }
                    if person.unread > 0 { Button("Mark read") { Task { await markRead() } }.disabled(busy) }
                }
            }
            .onChange(of: messages) { show(proxy) }
            .onChange(of: outcomes) { if !outcomes.isEmpty { show(proxy) } }
        }
        .privacySensitive()
        .navigationTitle(chat.label)
        .onAppear { draft = model.outbox.drafts[chat.id] ?? draft }
        .onChange(of: draft) { model.outbox.drafts[chat.id] = draft }
        .task { await load() }
        .onChange(of: outcomes.last?.isSent) { if outcomes.last?.isSent == true { Task { await load() } } }
        .sheet(item: $review) { frozen in
            ScrollView {
                ReviewCard(chat: chat, words: frozen.text) {
                    // The words are now above the field, with their outcome. Newer words stay in the field.
                    if VoiceSend.clean(draft) == frozen.text { draft = "" }
                    review = nil
                }.privacySensitive()
            }
        }
    }

    private struct Review: Identifiable { let text: String; var id: String { text } }

    /// A failure starts with the words and the reason, so show its top. Otherwise show the field.
    private func show(_ proxy: ScrollViewProxy) {
        if let last = outcomes.last, case .failed = last.state { proxy.scrollTo(last.id, anchor: .top) }
        else { proxy.scrollTo("compose", anchor: .bottom) }
    }

    private func look() {
        guard let words = VoiceSend.clean(draft) else { return }
        model.outbox.clearSent()
        review = Review(text: words)
    }

    private func load() async {
        do {
            messages = try await VoiceRuntime.messenger.gateway.recent(conversationID: chat.id, accountID: chat.accountID, limit: 10)
            for message in messages { model.outbox.arrived(message.id, VoiceMessenger.Delivery.once.spoken(chat.label)) }
            problem = nil
        } catch { problem = "I can't show the messages. " + VoiceFailure.loading(error) }
    }

    private func markRead() async {
        busy = true
        defer { busy = false }
        do {
            try await VoiceRuntime.messenger.gateway.markRead(conversationID: chat.id, accountID: chat.accountID)
            await model.refresh()
        } catch { problem = "They are not marked as read. " + VoiceFailure.loading(error) }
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
