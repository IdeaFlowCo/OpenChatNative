import SwiftUI

@main
struct OpenChatNativeApp: App {
    @StateObject private var session = SessionStore()
    private let watch: PhoneWatchRelay

    init() {
        #if DEBUG && targetEnvironment(simulator)
        SimulatorFixture.install()
        #endif
        let gateway = PhoneVoiceGateway()
        VoiceRuntime.messenger = VoiceMessenger(gateway: gateway, memory: .standard())
        watch = PhoneWatchRelay(gateway: gateway)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(session)
                .task { await session.restore() }
                .onChange(of: session.conversations.map(\.id)) {
                    VoiceRuntime.refreshSpokenNames()
                    if session.phase == .signedIn { HandsFreeSettings.publish(session.voiceDirectory) }
                }
                .onChange(of: session.phase) { if session.phase == .signedOut { HandsFreeSettings.publish(nil) } }
        }
    }
}

private struct RootView: View {
    @EnvironmentObject private var session: SessionStore

    var body: some View {
        Group {
            switch session.phase {
            case .restoring:
                LaunchView()
            case .signedOut:
                LoginView()
            case .signedIn:
                ConversationListView()
            }
        }
        .animation(.easeInOut(duration: 0.2), value: session.phase)
    }
}

private struct LaunchView: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color.accentColor, Color.indigo],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 18) {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.system(size: 58, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                Text("OpenChat")
                    .font(.largeTitle.bold())
                ProgressView()
                    .tint(.white)
            }
            .foregroundStyle(.white)
        }
    }
}
