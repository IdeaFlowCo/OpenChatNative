import SwiftUI

struct ConversationListView: View {
    @EnvironmentObject private var session: SessionStore
    @State private var path: [Conversation] = []
    @State private var showsVoice = false
    /// Unsent messages whose conversation is not in the list, so that no row below can show them.
    private var lost: [Outbox.Item] {
        session.outbox.items.filter { item in !item.isSent && !session.conversations.contains { $0.id == item.chat.id } }
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if session.conversationsLoading && session.conversations.isEmpty {
                    ProgressView("Loading conversations…")
                } else if session.conversations.isEmpty, session.listProblem == nil, lost.isEmpty {
                    ContentUnavailableView(
                        "No conversations",
                        systemImage: "bubble.left.and.bubble.right",
                        description: Text("Start one in OpenChat on the web, then it will appear here.")
                    )
                } else {
                    List {
                        if let problem = session.listProblem {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Your chats can’t be loaded.").font(.headline)
                                Text(problem).font(.subheadline).foregroundStyle(.secondary)
                                Button("Try again") { Task { try? await session.refreshConversations() } }
                            }
                        }
                        ForEach(lost) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("To \(item.chat.label)").font(.caption).foregroundStyle(.secondary)
                                Text(item.words).font(.subheadline)
                                Text(item.note).font(.caption).foregroundStyle(item.state == .sending ? Color.secondary : .orange)
                            }
                            .swipeActions { Button("Remove", role: .destructive) { session.outbox.remove(item.id) } }
                        }
                        ForEach(session.conversations) { conversation in
                            NavigationLink(value: conversation) {
                                ConversationRow(conversation: conversation)
                            }
                        }
                    }
                    .listStyle(.plain)
                    .refreshable { try? await session.refreshConversations() }
                }
            }
            .navigationTitle("Chats")
            .navigationDestination(for: Conversation.self) { conversation in
                ChatView(conversation: conversation)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(session.isLive ? Color.green : Color.orange)
                            .frame(width: 8, height: 8)
                        Text(session.isLive ? "Live" : "Connecting")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if let user = session.currentUser {
                            Text(user.displayName)
                        }
                        Button("Siri and Watch", systemImage: "applewatch") { showsVoice = true }
                        Text("Version \(BuildInfo.version) (\(BuildInfo.number))")
                        Button("Sign out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                            session.signOut()
                        }
                    } label: {
                        Image(systemName: "person.crop.circle")
                    }
                    .accessibilityLabel("Account and settings")
                }
            }
            .sheet(isPresented: $showsVoice) { VoiceSettingsView() }
        }
    }
}

private struct ConversationRow: View {
    @EnvironmentObject private var session: SessionStore
    let conversation: Conversation

    private var title: String { conversation.displayTitle(currentUserID: session.currentUser?.id) }
    private var otherUser: User? {
        conversation.participants?.map(\.user).first { $0.id != session.currentUser?.id }
    }

    var body: some View {
        HStack(spacing: 14) {
            AvatarView(title: title, isBot: otherUser?.isBot == true)

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title)
                        .font(.headline)
                        .lineLimit(1)
                    Spacer(minLength: 10)
                    if let date = conversation.sortDate == .distantPast ? nil : conversation.sortDate {
                        Text(date, format: .relative(presentation: .named))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let item = session.outbox.about(conversation.id).last(where: { !$0.isSent }) {
                    Text(item.state == .sending ? "Sending: \(item.words)" : item.isDoubt ? "Not confirmed: \(item.words)" : "Not sent: \(item.words)")
                        .font(.subheadline)
                        .foregroundStyle(item.state == .sending ? Color.secondary : .orange)
                        .lineLimit(2)
                } else {
                    Text(conversation.previewText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 6)
    }
}
