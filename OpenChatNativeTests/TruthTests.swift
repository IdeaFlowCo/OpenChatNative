import XCTest
@testable import OpenChatNative

/// Every confirmed message ends in a visible state that is true for that message.
final class TruthTests: XCTestCase {
    private let maya = VoiceRecipient(id: "c1", name: "Maya Chen"), omar = VoiceRecipient(id: "c2", name: "Omar Haddad")
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private struct Down: VoiceGateway {
        let failure: VoiceFailure
        func directory() async throws -> VoiceDirectory { throw failure }
        func recent(conversationID: String, accountID: String, limit: Int) async throws -> [VoiceMessage] { throw failure }
        func send(_ request: VoiceSend) async throws { throw failure }
        func markRead(conversationID: String, accountID: String) async throws { throw failure }
    }
    private func watch() -> (HandsFreeStore, VoiceMemory) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("truth-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return (HandsFreeStore(folder: folder), VoiceMemory(url: folder.appendingPathComponent("memory.json")))
    }
    private func yes(_ person: VoiceRecipient, _ text: String, after: TimeInterval = 0) -> Approval {
        Approval(accountID: "me", conversationID: person.id, label: person.name, text: text, approvedAt: start + after)
    }

    func testALaterMessageDoesNotHideAnEarlierRefusal() async throws {
        let (store, memory) = watch()
        let first = try await store.queue(yes(maya, "On my way"), memory)
        await store.finish(ApprovalResult(id: first.id, label: first.label, outcome: .notSent(.phoneLocked)), memory)
        let second = try await store.queue(yes(omar, "Running late", after: 60), memory)
        for outcome in [nil, ApprovalOutcome.sent] {
            if let outcome { await store.finish(ApprovalResult(id: second.id, label: second.label, outcome: outcome), memory) }
            let said = await store.status(now: start + 70, memory: memory) ?? ""
            XCTAssertTrue(said.contains("did not send your message to Maya Chen"), said)
            XCTAssertTrue(said.contains(outcome == nil ? "Queued on your iPhone for Omar Haddad" : "Sent to Omar Haddad"), said)
        }
        // Not by age either, and not by a message on the next day.
        try await _ = store.queue(yes(omar, "Hello", after: 200_000), memory)
        let later = await store.status(now: start + 200_010, memory: memory) ?? ""
        XCTAssertTrue(later.contains("did not send your message to Maya Chen"), later)
    }

    /// The person opens the Watch app while the iPhone is locked and a hands-free yes is on its way.
    func testOpeningTheAppMakesNoDoubtOfAClearAnswer() async throws {
        for failure in [VoiceFailure.phoneLocked, .phoneUnreachable, .offline] {
            for outcome in [ApprovalOutcome.sent, .notSent(.phoneLocked)] {
                let (store, memory) = watch()
                let waiting = try await store.queue(yes(maya, "On my way"), memory)
                do { _ = try await VoiceMessenger(gateway: Down(failure: failure), memory: memory, now: { [start] in start + 10 }).directory(); XCTFail() }
                catch { XCTAssertFalse(error.localizedDescription.contains("may already have been sent"), error.localizedDescription) }
                let during = await store.status(now: start + 10, memory: memory) ?? "", early = await store.doubts(now: start + 10, memory)
                XCTAssertTrue(during.contains("It isn't sent yet"), during)
                XCTAssertEqual(early, [], "“It isn't sent yet” and a doubt, together")

                await store.finish(ApprovalResult(id: waiting.id, label: waiting.label, outcome: outcome), memory)
                let after = await store.status(now: start + 20, memory: memory) ?? "", left = await store.doubts(now: start + 20, memory)
                XCTAssertTrue(after.contains(outcome == .sent ? "Sent to Maya Chen" : "did not send your message to Maya Chen"), after)
                XCTAssertFalse(after.contains("can't tell"), after)
                XCTAssertEqual(left, [])
            }
        }
    }

    /// With no clear answer the doubt stays, whatever else happens.
    func testARealDoubtStays() async throws {
        let (store, memory) = watch()
        let waiting = try await store.queue(yes(maya, "On my way"), memory)
        _ = try? await VoiceMessenger(gateway: Down(failure: .phoneLocked), memory: memory, now: { [start] in start + 10 }).directory()
        let silent = await store.status(now: start + 301, memory: memory) ?? "", doubts = await store.doubts(now: start + 301, memory)
        XCTAssertTrue(silent.contains("may already have been sent"), silent)
        XCTAssertEqual(doubts.count, 1)
        await store.finish(ApprovalResult(id: waiting.id, label: waiting.label, outcome: .unknown), memory)
        let unknown = await store.status(now: start + 310, memory: memory) ?? "", still = await store.doubts(now: start + 310, memory)
        XCTAssertTrue(unknown.contains("I can't tell"), unknown)
        XCTAssertEqual(still.count, 1)
    }

    func testNamesThatSoundTheSameAreAskedAndSaidDifferently() {
        let pairs = [("Ann Lee", "Anne Lee"), ("Jon Smith", "John Smyth"), ("Sara Cohen", "Sarah Kohen"), ("Catherine Moore", "Katherine Moor"),
                     ("Steven Hale", "Stephen Hale"), ("Aisha Khan", "Ayesha Khan"), ("Sean Reid", "Shawn Reed"), ("Geoff Kay", "Jeff Kay")]
        for (one, two) in pairs {
            let a = VoiceRecipient(id: "1", name: one, detail: "a@x.example"), b = VoiceRecipient(id: "2", name: two, detail: "b@x.example")
            let directory = VoiceDirectory(accountID: "me", accountName: "", recipients: [a, b, maya])
            XCTAssertEqual(directory.soundalikes(of: a).map(\.id), ["1", "2"], "\(one) and \(two)")
            XCTAssertEqual(directory.matches(two).map(\.id), ["1", "2"], "\(one) and \(two)")
            XCTAssertEqual(directory.label(a), "\(one) (a@x.example)")
            XCTAssertEqual(directory.label(b), "\(two) (b@x.example)")
            XCTAssertEqual(directory.matches(directory.label(b)).map(\.id), ["2"])
            XCTAssertEqual(directory.label(maya), "Maya Chen")
        }
        let ann = VoiceRecipient(id: "1", name: "Ann Lee"), anne = VoiceRecipient(id: "2", name: "Anne Park")
        XCTAssertEqual(VoiceDirectory(accountID: "me", accountName: "", recipients: [ann, anne]).matches("Ann").map(\.id), ["1", "2"])
    }

    func testNamesThatSoundDifferentAreNotAsked() {
        let names = ["Maya Chen", "Alex Kim", "Omar Haddad", "Robin Test", "Priya Shah", "Tom Baker", "Nina Patel", "Lena Fischer"]
        let people = names.map { VoiceRecipient(id: $0, name: $0) }, directory = VoiceDirectory(accountID: "me", accountName: "", recipients: people)
        for person in people {
            XCTAssertEqual(directory.soundalikes(of: person), [person])
            XCTAssertEqual(directory.label(person), person.name)
        }
    }
}
