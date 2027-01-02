import SwiftUI
import UserNotifications
import WatchConnectivity

/// The switch and the allowed people, and keeping the Watch's copy of them current.
@MainActor enum HandsFreeSettings {
    static var on: Bool { UserDefaults.standard.bool(forKey: HandsFree.switchKey) }
    static func allowed(_ accountID: String) -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: HandsFree.allowedKey(accountID)) ?? [])
    }
    static func allow(_ id: String, _ yes: Bool, accountID: String) {
        var ids = allowed(accountID)
        if yes { ids.insert(id) } else { ids.remove(id) }
        UserDefaults.standard.set(ids.sorted(), forKey: HandsFree.allowedKey(accountID))
    }

    private static var latest: HandsFreeNames?
    static func publish(_ directory: VoiceDirectory?) {
        latest = directory.flatMap { on ? HandsFreeNames(allowed: allowed($0.accountID), from: $0) : nil } ?? .off
        push()
    }
    static func push() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              let latest, let data = try? JSONEncoder().encode(latest) else { return }
        try? WCSession.default.updateApplicationContext([HandsFree.namesField: data])
    }

    static func canNotify() async -> Bool {
        let now = await UNUserNotificationCenter.current().notificationSettings()
        return now.authorizationStatus == .authorized && now.alertSetting != .disabled
    }
    static func askToNotify() async { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
    /// True if the person can have seen it.
    static func notify(_ result: ApprovalResult) async -> Bool {
        let content = UNMutableNotificationContent()
        content.title = "OpenChat from your Watch"
        content.body = result.spoken
        content.sound = .default
        do { try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "hands-free-\(result.id)", content: content, trigger: nil)) }
        catch { return false }
        return await canNotify()
    }
}

struct HandsFreeSection: View {
    @EnvironmentObject private var session: SessionStore
    @AppStorage(HandsFree.switchKey) private var on = false
    @State private var allowed: Set<String> = []
    @State private var canNotify = true
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Section {
            Toggle("Send by voice from Watch without a tap", isOn: $on)
            if on, !canNotify {
                Text("OpenChat may not show notifications on this iPhone, so it can't tell you whether a message was sent. Hands-free still works. Check in OpenChat on your Watch.")
                    .font(.footnote)
                Button("Open Notification Settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                }
            }
            if on, let directory = session.voiceDirectory {
                ForEach(HandsFreeNames.offered(directory)) { person in
                    Toggle(directory.label(person), isOn: Binding(
                        get: { allowed.contains(person.id) },
                        set: { yes in
                            HandsFreeSettings.allow(person.id, yes, accountID: directory.accountID)
                            allowed = HandsFreeSettings.allowed(directory.accountID)
                            HandsFreeSettings.publish(directory)
                        }))
                }
            }
        } header: { Text("Hands-free (test)") } footer: {
            Text(on ? "Choose who your Watch may message this way. Siri repeats the name and the words and waits for your yes. Your iPhone then has five minutes to send. While this iPhone is locked it sends nothing, unless Watch use while locked is on above."
                    : "Off. Your Watch asks you to tap Send.")
        }
        .onAppear { allowed = HandsFreeSettings.allowed(session.voiceDirectory?.accountID ?? "") }
        .onChange(of: on) { _, isOn in
            HandsFreeSettings.publish(session.voiceDirectory)
            if isOn { Task { await HandsFreeSettings.askToNotify(); canNotify = await HandsFreeSettings.canNotify() } }
        }
        .onChange(of: phase, initial: true) {
            // While the first question is open there is no answer to report yet.
            if phase == .active, on { Task { canNotify = await HandsFreeSettings.canNotify() } }
        }
    }
}

extension SessionStore {
    var voiceDirectory: VoiceDirectory? {
        guard phase == .signedIn, let me = currentUser else { return nil }
        return VoiceDirectory(accountID: me.id, accountName: me.displayName, recipients: conversations.map { $0.voiceRecipient(me: me.id) })
    }
}
