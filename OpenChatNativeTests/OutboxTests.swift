import XCTest
@testable import OpenChatNative

@MainActor final class OutboxTests: XCTestCase {
    private let alex = VoiceRecipient(id: "a1", name: "Alex Kim", detail: "alex@design.example")
    private let other = VoiceRecipient(id: "a2", name: "Alex Kim", detail: "alex@sales.example")
    private let omar = VoiceRecipient(id: "o", name: "Omar Haddad")
    private var directory: VoiceDirectory { VoiceDirectory(accountID: "me", accountName: "", recipients: [alex, other, omar]) }

    func testASecondMessageIsNotTakenWhileOneIsBeingSent() async throws {
        let outbox = Outbox(), first = directory.chat(omar), second = directory.chat(alex)
        let sending = outbox.send("One", to: first) { _ in try await Task.sleep(for: .milliseconds(50)); return "Sent to Omar Haddad." }
        XCTAssertEqual(outbox.wait, "Still sending your message to Omar Haddad. You can send this one when that ends.")
        XCTAssertNil(outbox.send("Two", to: second) { _ in XCTFail("Two at once"); return "" })
        await sending?.value
        XCTAssertNil(outbox.wait)
        XCTAssertEqual(outbox.items.map(\.note), ["Sent to Omar Haddad."])
        // Now it can go, and the line about the first one ends with it.
        await outbox.send("Two", to: second) { item in "Sent to \(item.chat.label)." }?.value
        XCTAssertEqual(outbox.items.map(\.words), ["Two"])
        XCTAssertEqual(outbox.items.map(\.note), ["Sent to Alex Kim (alex@design.example)."])
    }

    func testARefusedMessageKeepsItsWordsAndAnotherOneDoesNotHideIt() async throws {
        let outbox = Outbox()
        await outbox.send("One", to: directory.chat(alex)) { _ in throw VoiceFailure.phoneUnreachable }?.value
        await outbox.send("Two", to: directory.chat(alex)) { _ in "Sent." }?.value
        await outbox.send("Three", to: directory.chat(omar)) { _ in throw VoiceFailure.offline }?.value
        XCTAssertEqual(outbox.items.map(\.words), ["One", "Three"])
        XCTAssertEqual(outbox.about("a1").map(\.note), ["Not sent. I can't reach OpenChat on your iPhone."])
        XCTAssertFalse(outbox.items.contains(where: \.isDoubt))
        // Trying again ends that line, and keeps the message id.
        let id = outbox.about("a1")[0].id
        await outbox.send("One", to: directory.chat(alex)) { item in XCTAssertEqual(item.id, id); return "Sent." }?.value
        XCTAssertEqual(outbox.about("a1").map(\.note), ["Sent."])
    }

    func testADoubtStaysADoubtUntilSomethingIsKnown() async throws {
        let outbox = Outbox(), chat = directory.chat(omar)
        await outbox.send("Hi", to: chat) { _ in throw VoiceFailure.unconfirmed }?.value
        let id = outbox.items[0].id
        XCTAssertTrue(outbox.items[0].note.contains("It may already have been sent"))
        // A clear failure now says nothing about the first try.
        await outbox.send("Hi", to: chat) { item in XCTAssertEqual(item.id, id); throw VoiceFailure.offline }?.value
        XCTAssertTrue(outbox.items[0].isDoubt)
        XCTAssertFalse(outbox.items[0].note.contains("Not sent"))
        outbox.arrived("something else", "Sent.")
        XCTAssertTrue(outbox.items[0].isDoubt)
        outbox.arrived(id, "Sent.")
        XCTAssertEqual(outbox.items.map(\.note), ["Sent."])
    }

    /// The same words to two people who share a name are two messages.
    func testTheSameWordsToAnotherPersonAreAnotherMessage() async throws {
        let outbox = Outbox()
        for person in [alex, other] { await outbox.send("Hi", to: directory.chat(person)) { _ in throw VoiceFailure.offline }?.value }
        XCTAssertEqual(Set(outbox.items.map(\.id)).count, 2)
        XCTAssertEqual(outbox.items.map(\.chat.label), ["Alex Kim (alex@design.example)", "Alex Kim (alex@sales.example)"])
    }
}
