import Foundation

#if DEBUG && targetEnvironment(simulator)
/// Synthetic account for simulator checks: `--fixture-url http://localhost:PORT`.
/// Kept in defaults so a background launch by Siri or the Watch finds it too. Absent from release and device builds.
enum SimulatorFixture {
    private static let key = "simulator.fixtureURL"

    static func install() {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--fixture-url"), arguments.indices.contains(index + 1) else { return }
        UserDefaults.standard.set(arguments[index + 1], forKey: key)
    }
    static var url: URL? {
        guard let url = UserDefaults.standard.string(forKey: key).flatMap(URL.init(string:)),
              ["localhost", "127.0.0.1"].contains(url.host ?? "") else { return nil }
        return url
    }
    static var session: StoredSession? {
        url.map { _ in StoredSession(token: "synthetic", user: CurrentUser(id: "me", email: "robin@example.com", name: "Robin Test")) }
    }
}
#endif
