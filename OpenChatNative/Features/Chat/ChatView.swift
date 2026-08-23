import SwiftUI

struct ChatView: View {
    @EnvironmentObject private var session: SessionStore
    let conversation: Conversation

    @State private var messages: [Message] = []
    @State private var draft = ""
    @State private var isLoading = true
    @State private var isSending = false
    @State private var errorMessage: String?

    private var title: String { conversation.displayTitle(currentUserID: session.currentUser?.id) }

    var body: some View {
        VStack(spacing: 0) {
            messageTimeline
            Divider()
            composer
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await start() }
        .onDisappear { session.leaveConversation(conversation.id) }
        .alert("Couldn’t send message", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "Unknown error")
        }
    }

    private var messageTimeline: some View {
        ScrollViewReader { proxy in
            Group {
                if isLoading {
                    ProgressView("Loading messages…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if messages.isEmpty {
                    ContentUnavailableView(
                        "Start the conversation",
                        systemImage: "hand.wave",
                        description: Text("Say hello to \(title).")
                    )
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(messages) { message in
                                MessageBubble(
                                    message: message,
                                    isMine: message.senderId == session.currentUser?.id
                                )
                                .id(message.id)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 16)
                    }
                    .onChange(of: messages.count) {
                        if let id = messages.last?.id {
                            withAnimation { proxy.scrollTo(id, anchor: .bottom) }
                        }
                    }
                }
            }
            .onChange(of: isLoading) {
                if !isLoading, let id = messages.last?.id {
                    proxy.scrollTo(id, anchor: .bottom)
                }
            }
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Message", text: $draft, axis: .vertical)
                .lineLimit(1...6)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.secondary.opacity(0.12), in: .rect(cornerRadius: 20))
                .submitLabel(.send)
                .onSubmit { send() }

            Button(action: send) {
                Group {
                    if isSending {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 17, weight: .bold))
                    }
                }
                .frame(width: 40, height: 40)
                .background(Color.accentColor, in: Circle())
                .foregroundStyle(.white)
            }
            .disabled(isSending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .opacity(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1)
            .accessibilityLabel("Send message")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func start() async {
        do {
            messages = try await session.loadMessages(conversationID: conversation.id)
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
        session.joinConversation(conversation.id) { message in
            appendIfNeeded(message)
        }
    }

    private func send() {
        let content = draft
        draft = ""
        isSending = true
        Task {
            do {
                let sent = try await session.sendMessage(content, conversationID: conversation.id)
                appendIfNeeded(sent)
            } catch {
                draft = content
                errorMessage = error.localizedDescription
            }
            isSending = false
        }
    }

    private func appendIfNeeded(_ message: Message) {
        guard message.conversationId == conversation.id,
              !messages.contains(where: { $0.id == message.id }) else { return }
        messages.append(message)
        messages.sort { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
    }
}

private struct MessageBubble: View {
    let message: Message
    let isMine: Bool

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if isMine { Spacer(minLength: 52) }
            if !isMine {
                AvatarView(title: message.sender?.displayName ?? "User", size: 28)
            }

            VStack(alignment: isMine ? .trailing : .leading, spacing: 4) {
                if !isMine, let sender = message.sender?.displayName {
                    Text(sender)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Text(message.content)
                    .textSelection(.enabled)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
                    .background(isMine ? Color.accentColor : Color.secondary.opacity(0.14), in: .rect(cornerRadius: 17))
                    .foregroundStyle(isMine ? .white : .primary)

                if let date = message.date {
                    Text(date, format: .dateTime.hour().minute())
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            if !isMine { Spacer(minLength: 52) }
        }
        .frame(maxWidth: .infinity)
    }
}
