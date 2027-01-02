import SwiftUI
import UIKit
import WatchConnectivity

/// Voice on the iPhone uses the saved session directly, so it works when Siri launches the app in the background.
struct PhoneVoiceGateway: VoiceGateway {
    var load: @Sendable () throws -> StoredSession? = { try KeychainStore.load() }
    var client: @Sendable () -> APIClient = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 7
        configuration.timeoutIntervalForResource = 8
        configuration.waitsForConnectivity = false
        var client = APIClient.production
        client.session = URLSession(configuration: configuration)
        return client
    }

    private func signedIn(as accountID: String? = nil) throws -> (APIClient, CurrentUser) {
        guard let stored = try? load() else { throw VoiceFailure.signedOut }
        if let accountID, accountID != stored.user.id { throw VoiceFailure.accountChanged }
        return (client().authenticated(with: stored.token), stored.user)
    }

    func directory() async throws -> VoiceDirectory {
        let (api, me) = try signedIn()
        let conversations = try await reading { try await api.conversations() }
        return VoiceDirectory(accountID: me.id, accountName: me.displayName,
                              recipients: conversations.sorted { $0.sortDate > $1.sortDate }.map { $0.voiceRecipient(me: me.id) })
    }

    func recent(conversationID: String, accountID: String, limit: Int) async throws -> [VoiceMessage] {
        let (api, _) = try signedIn(as: accountID)
        let page = try await reading { try await api.messages(conversationID: conversationID) }
        return page.messages.filter { $0.deletedAt == nil }.suffix(limit).map {
            VoiceMessage(id: $0.id, senderID: $0.senderId, senderName: $0.sender?.displayName ?? "Someone",
                         text: $0.content, sentAt: $0.date)
        }
    }

    func send(_ request: VoiceSend) async throws {
        let (api, _) = try signedIn(as: request.accountID)
        do {
            let sent = try await api.sendMessage(request.text, conversationID: request.conversationID, id: request.id)
            guard sent.id == request.id, sent.conversationId == request.conversationID else { throw VoiceFailure.unconfirmed }
        } catch { throw Self.sendFailure(error) }
    }

    func markRead(conversationID: String, accountID: String) async throws {
        let (api, _) = try signedIn(as: accountID)
        try await reading { try await api.markRead(conversationID: conversationID) }
    }

    private func reading<Value>(_ work: () async throws -> Value) async throws -> Value {
        do { return try await work() } catch let APIError.http(status, _) where status == 401 { throw VoiceFailure.signedOut }
        catch { throw VoiceFailure.offline }
    }

    /// Only failures that prove the request never took effect count as "not sent".
    static func sendFailure(_ error: Error) -> VoiceFailure {
        switch error {
        case let failure as VoiceFailure: return failure
        case APIError.http(status: 401, _): return .signedOut
        case let APIError.http(status, message) where (400..<500).contains(status) && status != 408:
            return .rejected((message ?? "error \(status)") + ".")
        case let error as URLError where [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed].contains(error.code):
            return .offline
        default: return .unconfirmed
        }
    }
}

extension Conversation {
    func voiceRecipient(me: String) -> VoiceRecipient {
        let others = (participants ?? []).map(\.user).filter { $0.id != me }
        return VoiceRecipient(id: id, name: displayTitle(currentUserID: me),
                              detail: others.count == 1 ? others[0].email : Self.members(others),
                              isGroup: type == "group" || others.count > 1,
                              unread: unreadCount ?? 0, canPost: canPost ?? true)
    }
    /// Tells apart two groups with one name.
    private static func members(_ others: [User]) -> String? {
        let names = others.map(\.displayName).sorted()
        guard !names.isEmpty else { return nil }
        return "with " + names.prefix(3).joined(separator: ", ") + (names.count > 3 ? " and \(names.count - 3) more" : "")
    }
}

/// Answers the Watch. Created at launch because the system can start the app in the background for a Watch message.
final class PhoneWatchRelay: NSObject, WCSessionDelegate {
    private let responder: WireResponder
    private let desk: ApprovalDesk

    init(gateway: any VoiceGateway) {
        desk = ApprovalDesk(gateway: gateway) { accountID in
            await MainActor.run {
                ApprovalDesk.Rules(on: HandsFreeSettings.on,
                                   unlocked: LockPolicy.permits(phoneUnlocked: UIApplication.shared.isProtectedDataAvailable,
                                                                allowWhileLocked: UserDefaults.standard.bool(forKey: LockPolicy.key)),
                                   allowed: HandsFreeSettings.allowed(accountID))
            }
        }
        responder = WireResponder(gateway: gateway) {
            await MainActor.run {
                LockPolicy.permits(phoneUnlocked: UIApplication.shared.isProtectedDataAvailable,
                                   allowWhileLocked: UserDefaults.standard.bool(forKey: LockPolicy.key))
            }
        }
        super.init()
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        guard state == .activated else { return }
        Task { @MainActor in
            HandsFreeSettings.push()
            for result in await desk.settleUnfinished() { await report(result) }
        }
    }

    /// A queued approval from the Watch. The system may have started this app in the background to deliver it.
    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        guard let data = userInfo[HandsFree.approvalField] as? Data, data.count <= 16_384,
              let approval = try? JSONDecoder().decode(Approval.self, from: data) else { return }
        Task { @MainActor in
            let background = UIApplication.shared.beginBackgroundTask(withName: "Watch approval")
            if let result = await desk.handle(approval) { await report(result) }
            UIApplication.shared.endBackgroundTask(background)
        }
    }
    @MainActor private func report(_ result: ApprovalResult) async {
        var result = result
        if !result.isRepeat { result.wasShown = await HandsFreeSettings.notify(result) }
        if WCSession.default.activationState == .activated, let data = try? JSONEncoder().encode(result) {
            WCSession.default.transferUserInfo([HandsFree.resultField: data])
        }
    }
    /// A list published before the Watch app was installed never arrives, so offer it again.
    func sessionWatchStateDidChange(_ session: WCSession) { Task { @MainActor in HandsFreeSettings.push() } }
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    func session(_ session: WCSession, didReceiveMessageData data: Data, replyHandler: @escaping (Data) -> Void) {
        Task { @MainActor in
            let background = UIApplication.shared.beginBackgroundTask(withName: "Watch request")
            var reply = WireReply.failed(.rejected("Update OpenChat on both devices."))
            if data.count <= 16_384, let request = try? JSONDecoder().decode(WireRequest.self, from: data) {
                reply = await responder.answer(request)
            }
            replyHandler((try? JSONEncoder().encode(reply)) ?? Data())
            UIApplication.shared.endBackgroundTask(background)
        }
    }
}

struct VoiceSettingsView: View {
    @AppStorage(LockPolicy.key) private var allowWhileLocked = false
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: SessionStore
    @State private var unsettled: [VoiceMemory.Attempt] = []

    var body: some View {
        NavigationStack {
            Form {
                UnsettledSection(attempts: unsettled, directory: session.voiceDirectory) {
                    await VoiceRuntime.messenger.memory.dismiss($0)
                    unsettled = await VoiceRuntime.messenger.memory.unsettled()
                }
                Section("Say to Siri") {
                    Text("“Send a message with OpenChat”")
                    Text("“Read my OpenChat messages”")
                    Text("“Reply in OpenChat”")
                }
                Section {
                    Toggle("Allow Watch use while iPhone is locked", isOn: $allowWhileLocked)
                } footer: {
                    Text("When off, your Watch can read and send only while this iPhone is unlocked. Your Watch must be unlocked either way.")
                }
                HandsFreeSection()
                Section("Build") {
                    LabeledContent("Version", value: "\(BuildInfo.version) (\(BuildInfo.number))")
                    LabeledContent("Built (UTC)", value: BuildInfo.built)
                    LabeledContent("Source", value: BuildInfo.source)
                    LabeledContent("Channel", value: BuildInfo.channel)
                    LabeledContent("Latest change", value: BuildInfo.latestChange)
                }
            }
            .navigationTitle("Siri and Watch")
            .task { unsettled = await VoiceRuntime.messenger.memory.unsettled() }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
