import Combine
import Foundation

/// The Watch's list of people: when to load it, when to stop trying, and when to say that it is old.
@MainActor class PeopleList: ObservableObject {
    /// Only ever what the iPhone answered last. After a failed try there is no list, rather than an old one.
    /// While the list is on the screen, people keep their order, so that no one moves under a finger.
    @Published private(set) var directory: VoiceDirectory?
    @Published private(set) var problem: String?
    @Published private(set) var loading = false
    /// Set when the app comes back to a list that may have changed meanwhile, so that the screen can say so.
    @Published private(set) var oldSince: Date?

    /// Set to false when nobody can touch the list. It then takes the newest order.
    var isOnScreen = true { didSet { if !isOnScreen, let newest, directory != newest { directory = newest } } }

    private var loadedAt: Date?, again = false, newest: VoiceDirectory?
    private let load: () async throws -> VoiceDirectory, now: () -> Date

    init(now: @escaping () -> Date = Date.init, load: @escaping () async throws -> VoiceDirectory) { self.now = now; self.load = load }

    /// One try each time the app comes to the front without a list. No timer, so an app left open asks nothing.
    func becameActive() async {
        if loading { again = true } // The try under way may have lost its link while the app was covered.
        else if directory == nil { await refresh() }
        else if let loadedAt, now().timeIntervalSince(loadedAt) > 60 { oldSince = loadedAt }
    }

    func refresh() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        again = false
        if directory == nil { problem = nil }
        var failure: String?
        repeat {
            if failure != nil { again = false }
            do { show(try await load()); failure = nil } catch { newest = nil; directory = nil; failure = VoiceFailure.loading(error) }
        } while directory == nil && again
        problem = failure
        loadedAt = directory == nil ? nil : now()
        oldSince = nil
    }

    private func show(_ latest: VoiceDirectory) {
        newest = latest
        guard isOnScreen, let directory else { directory = latest; return }
        let arranged = latest.inOrder(of: directory)
        if arranged != directory { self.directory = arranged }
    }
}

extension VoiceDirectory {
    /// The same people and details, with those already in `shown` where they were, and new ones after them.
    func inOrder(of shown: VoiceDirectory) -> VoiceDirectory {
        guard shown.accountID == accountID else { return self }
        let places = Dictionary(shown.recipients.enumerated().map { ($1.id, $0) }, uniquingKeysWith: min)
        let kept = recipients.filter { places[$0.id] != nil }.sorted { places[$0.id]! < places[$1.id]! }
        return VoiceDirectory(accountID: accountID, accountName: accountName, recipients: kept + recipients.filter { places[$0.id] == nil })
    }
}
