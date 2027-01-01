import Combine
import Foundation

/// The Watch's list of people: when to load it, when to stop trying, and when to say that it is old.
@MainActor class PeopleList: ObservableObject {
    /// Only ever what the iPhone answered last. After a failed try there is no list, rather than an old one.
    @Published private(set) var directory: VoiceDirectory?
    @Published private(set) var problem: String?
    @Published private(set) var loading = false
    /// Set when the app comes back to a list that may have changed meanwhile, so that the screen can say so.
    @Published private(set) var oldSince: Date?

    private var loadedAt: Date?, again = false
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
            do { directory = try await load(); failure = nil } catch { directory = nil; failure = VoiceFailure.loading(error) }
        } while directory == nil && again
        problem = failure
        loadedAt = directory == nil ? nil : now()
        oldSince = nil
    }
}
