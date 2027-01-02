import XCTest
@testable import OpenChatNative

/// What happens after a yes that did not end at once: later answers, a stopped app, a second opinion, a list that changes.
/// Each of the first five groups fails on 0.5.7 (76f45f5).
@MainActor final class AfterwardsTests: XCTestCase {
    private let maya = VoiceRecipient(id: "c1", name: "Maya Chen"), omar = VoiceRecipient(id: "c2", name: "Omar Haddad")
    private let alex = VoiceRecipient(id: "c3", name: "Alex Kim"), priya = VoiceRecipient(id: "c4", name: "Priya Shah")
    private var now = Date(timeIntervalSince1970: 1_800_000_000)
    private var folder: URL!
    private var people: VoiceDirectory { VoiceDirectory(accountID: "me", accountName: "", recipients: [maya, omar]) }

    override func setUp() async throws { folder = FileManager.default.temporaryDirectory.appendingPathComponent("afterwards-\(UUID())") }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func memory() -> VoiceMemory { VoiceMemory(url: folder.appendingPathComponent("memory.json")) }
    private func voice(_ gateway: FakeGateway, _ memory: VoiceMemory) -> VoiceMessenger {
        let now = now
        return VoiceMessenger(gateway: gateway, memory: memory, now: { now })
    }
    private func yes(_ person: VoiceRecipient, _ text: String) -> Approval {
        Approval(accountID: "me", conversationID: person.id, label: person.name, text: text, approvedAt: now)
    }
    private func answer(_ approval: Approval, _ outcome: ApprovalOutcome, wasShown: Bool? = nil) -> ApprovalResult {
        var result = ApprovalResult(id: approval.id, label: approval.label, outcome: outcome)
        result.wasShown = wasShown
        return result
    }

    // MARK: 1. “Sent” ends it

    func testSentLeavesNothingBehindWhenThePeopleListFailedMeanwhile() async throws {
        let gateway = FakeGateway(people), memory = memory()
        await gateway.setDelay(.milliseconds(200))
        async let first = voice(gateway, memory).sendConfirmed("On my way", to: maya, accountID: "me")
        try await Task.sleep(for: .milliseconds(60))
        let down = FakeGateway(people)
        await down.set(directoryFails: .phoneUnreachable)
        _ = try? await voice(down, memory).directory()
        let running = await memory.hasUnsettled()
        XCTAssertTrue(running, "The send must still be under way here")
        let sent = try await first
        XCTAssertEqual(sent, .sent)

        now += 3 * 86_400
        let later = try await voice(gateway, memory).sendConfirmed("On my way", to: maya, accountID: "me")
        XCTAssertEqual(later, .sent, "Held back days later")
        let copies = await gateway.stored.count
        XCTAssertEqual(copies, 2)
    }

    /// The one case in which an id outlives “Sent”: the person was told that a repeat is safe, and the answer came after that.
    private func promisedThenSent(_ store: HandsFreeStore, _ memory: VoiceMemory) async throws -> Approval {
        let approval = try await store.queue(yes(maya, "On my way"), memory), gateway = FakeGateway(people)
        await gateway.set(faults: [.instead(.unconfirmed), .instead(.unconfirmed)], readsFail: true)
        do { _ = try await voice(gateway, memory).sendConfirmed("On my way", to: maya, accountID: "me"); XCTFail() }
        catch { XCTAssertTrue(error.localizedDescription.contains("only one copy")) }
        await store.finish(answer(approval, .sent), memory)
        _ = try await store.queue(yes(omar, "Running late"), memory)
        return approval
    }
    private func idNow(_ memory: VoiceMemory) async throws -> String {
        let (id, _) = try await memory.reserve(accountID: "me", conversationID: maya.id, text: "On my way", now: now)
        return id
    }

    func testWhatHoldsWordsBackIsShownAndCanBeCleared() async throws {
        let store = HandsFreeStore(folder: folder), memory = memory(), approval = try await promisedThenSent(store, memory)
        now += 1_200
        let card = await store.cards(now: now, memory: memory).first { $0.id == approval.id }
        XCTAssertNotNil(card, "Something holds these words back, and nothing says so")
        XCTAssertEqual(card?.canClear, true)
        await store.clear(approval.id, memory)
        let id = try await idNow(memory)
        XCTAssertNotEqual(id, approval.messageID)
        let gone = await store.cards(now: now, memory: memory).contains { $0.id == approval.id }
        XCTAssertFalse(gone)
    }

    func testNothingHoldsWordsBackForEver() async throws {
        let store = HandsFreeStore(folder: folder), memory = memory(), approval = try await promisedThenSent(store, memory)
        now += 60
        let soon = try await idNow(memory)
        XCTAssertEqual(soon, approval.messageID, "The promise still holds")
        now += 2 * 3_600
        let later = try await idNow(memory)
        XCTAssertNotEqual(later, approval.messageID)
    }

    func testAnOldDoubtHoldsNothingBackAndIsStillShown() async throws {
        let memory = memory(), old = try await idNow(memory)
        now += 6 * 86_400
        let same = try await idNow(memory)
        XCTAssertEqual(same, old)
        now += 8 * 86_400
        let new = try await idNow(memory), shown = await memory.unsettled().map(\.id)
        XCTAssertNotEqual(new, old)
        XCTAssertEqual(shown, [old, new])
        await memory.settle(new, tries: 1)
        let left = await memory.unsettled().map(\.id)
        XCTAssertEqual(left, [old], "Another message's “Sent” is no proof about this one")
    }

    /// Hands-free asks, and “Sent” arrives before the yes. The person was told that there will be one copy.
    func testADoubtSettledDuringTheQuestionStaysOneMessage() async throws {
        let store = HandsFreeStore(folder: folder), memory = memory(), first = try await store.queue(yes(maya, "On my way"), memory)
        now += 400
        let earlier = await memory.earlier(accountID: "me", conversationID: maya.id, text: "On my way", now: now)
        XCTAssertEqual(earlier, .doubt(id: first.messageID))
        await store.finish(answer(first, .sent), memory)
        let left = await memory.hasUnsettled()
        XCTAssertFalse(left, "A question must write nothing down")
        let second = try await store.queue(yes(maya, "On my way"), memory, doubt: first.messageID)
        XCTAssertEqual(second.messageID, first.messageID)
        XCTAssertTrue(second.isRepeat)
    }

    // MARK: 2. Words outlive the app

    private func outbox() -> Outbox { Outbox(file: folder.appendingPathComponent("confirmed.json"), now: { self.now }) }
    private func copyOfFile() -> String? { try? String(contentsOf: folder.appendingPathComponent("confirmed.json"), encoding: .utf8) }

    func testConfirmedWordsAreThereAfterTheAppWasStopped() async throws {
        let before = outbox()
        await before.send("Refused", to: people.chat(maya)) { _ in throw VoiceFailure.offline }?.value
        await before.send("Lost answer", to: people.chat(maya)) { _ in throw VoiceFailure.unconfirmed }?.value
        let halfway = before.send("Halfway", to: people.chat(omar)) { _ in try await Task.sleep(for: .seconds(60)); return "Sent." }
        defer { halfway?.cancel() }
        let ids = before.items.map(\.id)

        // The system stops the app here.
        let after = outbox()
        XCTAssertEqual(after.items.map(\.words), ["Refused", "Lost answer", "Halfway"])
        XCTAssertEqual(after.items.map(\.id), ids)
        XCTAssertEqual(after.items.map(\.at), [now, now, now])
        XCTAssertEqual(after.items.map(\.chat.label), ["Maya Chen", "Maya Chen", "Omar Haddad"])
        XCTAssertEqual(after.items.map(\.isDoubt), [false, true, true])
        guard after.items.count == 3 else { return }
        XCTAssertEqual(after.items[0].note, "Not sent. OpenChat is offline.")
        XCTAssertTrue(after.items[2].note(now: now).contains("may already have been sent"), after.items[2].note)
        XCTAssertNil(after.wait, "Nothing may be sent without a new yes")

        // A new yes is for the same message.
        var sent: [Outbox.Item] = []
        await after.send("Halfway", to: people.chat(omar)) { sent.append($0); return "Sent to Omar Haddad." }?.value
        XCTAssertEqual(sent.map(\.id), [ids[2]])
        XCTAssertEqual(sent.map(\.isAgain), [true])
        XCTAssertEqual(outbox().items.map(\.words), ["Refused", "Lost answer"])
    }

    func testTheFileIsPrivateAndEmptyOnceEverythingIsKnown() async throws {
        let box = outbox()
        await box.send("Refused", to: people.chat(maya)) { _ in throw VoiceFailure.offline }?.value
        await box.send("Second", to: people.chat(omar)) { _ in throw VoiceFailure.offline }?.value
        let file = folder.appendingPathComponent("confirmed.json")
        XCTAssertEqual(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        await box.send("Refused", to: people.chat(maya)) { _ in "Sent." }?.value
        XCTAssertEqual(copyOfFile()?.contains("Refused"), false)
        box.remove(box.about("c2")[0].id)
        XCTAssertNil(copyOfFile())
        await box.send("Third", to: people.chat(omar)) { _ in throw VoiceFailure.offline }?.value
        XCTAssertNotNil(copyOfFile())
        box.keepOnly(accountID: "someone-else")
        XCTAssertNil(copyOfFile())
        await box.send("Fourth", to: people.chat(omar)) { _ in throw VoiceFailure.offline }?.value
        box.clear() // Sign-out.
        XCTAssertNil(copyOfFile())
        XCTAssertEqual(outbox().items, [])
    }

    func testADoubtFromLastWeekSaysThatItIsANewMessage() async throws {
        await outbox().send("Hi", to: people.chat(maya)) { _ in throw VoiceFailure.unconfirmed }?.value
        now += 8 * 86_400
        let box = outbox(), old = try XCTUnwrap(box.items.first)
        XCTAssertTrue(old.note(now: now).contains("counts as a new message"), old.note(now: now))
        await box.send("Hi", to: people.chat(maya)) { item in XCTAssertNotEqual(item.id, old.id); XCTAssertFalse(item.isAgain); return "Sent." }?.value
    }

    func testHandsFreeWordsStayUntilTheMessageIsSent() async throws {
        let memory = memory()
        func store() -> HandsFreeStore { HandsFreeStore(folder: folder) }
        func words() async -> [String?] { await store().cards(now: now, memory: memory).map(\.words) }
        let refused = try await store().queue(yes(maya, "On my way"), memory)
        await store().finish(answer(refused, .notSent(.phoneLocked)), memory)
        let silent = try await store().queue(yes(omar, "Running late"), memory)
        now += 2 * 86_400
        let shown = await words()
        XCTAssertEqual(shown, ["Running late", "On my way"])
        await store().finish(answer(silent, .sent), memory)
        let left = await words()
        XCTAssertEqual(left.compactMap { $0 }, ["On my way"])
        await store().forgetWords(except: "me")
        let mine = await words()
        XCTAssertEqual(mine.compactMap { $0 }, ["On my way"])
        await store().forgetWords(except: nil) // Signed out.
        let none = await words()
        XCTAssertEqual(none.compactMap { $0 }, [])
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(text.contains("On my way") || text.contains("Running late"))
        }
    }

    // MARK: 3. Somebody tells the person

    func testTheWatchSaysWhatTheIPhoneCouldNotShow() async throws {
        for (shown, told) in [(true, false), (false, true), (nil, true)] as [(Bool?, Bool)] {
            let store = HandsFreeStore(folder: folder.appendingPathComponent("\(UUID())")), memory = memory()
            let approval = try await store.queue(yes(maya, "On my way"), memory), result = answer(approval, .notSent(.phoneLocked), wasShown: shown)
            // As it travels.
            let arrived = try JSONDecoder().decode(ApprovalResult.self, from: JSONEncoder().encode(result))
            let news = await store.finish(arrived, memory), notice = await store.notice(for: arrived)
            XCTAssertTrue(news)
            XCTAssertEqual(notice != nil, told, "\(String(describing: shown))")
            if let notice { XCTAssertTrue(notice.contains("did not send your message to Maya Chen"), notice) }
        }
    }

    // MARK: 4. One answer

    func testICantTellIsSaidEverywhere() async throws {
        let store = HandsFreeStore(folder: folder), memory = memory(), approval = try await store.queue(yes(maya, "On my way"), memory)
        await store.finish(answer(approval, .unknown), memory)
        now += 30
        let gateway = FakeGateway(people), voice = voice(gateway, memory)
        await gateway.set(directoryFails: .phoneLocked)
        let card = await store.status(now: now, memory: memory) ?? "", siri = await voice.cancelled()
        var failure = ""
        do { _ = try await voice.directory() } catch { failure = error.localizedDescription }
        XCTAssertTrue(card.contains("I can't tell"), card)
        for said in [siri, failure] {
            XCTAssertFalse(said.contains("still waiting"), said)
            XCTAssertTrue(said.contains("may already have been sent"), said)
        }
    }

    // MARK: 5. Nobody moves under a finger

    func testPeopleKeepTheirPlacesWhileTheListIsOnTheScreen() async {
        var answers = [[maya, omar, alex], [priya, alex, maya, omar], [omar, priya, alex]]
        let list = PeopleList { VoiceDirectory(accountID: "me", accountName: "", recipients: answers.removeFirst()) }
        await list.refresh()
        await list.refresh()
        XCTAssertEqual(list.directory?.recipients.map(\.id), ["c1", "c2", "c3", "c4"])
        await list.refresh()
        XCTAssertEqual(list.directory?.recipients.map(\.id), ["c2", "c3", "c4"])
    }
}

/// The parts of the list that are new in 0.5.8.
@MainActor final class NewsTests: XCTestCase {
    private func directory(_ ids: [String], account: String = "me", unread: Int = 0) -> VoiceDirectory {
        VoiceDirectory(accountID: account, accountName: "", recipients: ids.map { VoiceRecipient(id: $0, name: $0, unread: unread) })
    }

    func testTheNewestOrderComesWhenNobodyCanTouchTheList() async {
        var answers = [directory(["a", "b"]), directory(["b", "a"], unread: 2), directory(["c"], account: "other")]
        let list = PeopleList { answers.removeFirst() }
        await list.refresh(); await list.refresh()
        XCTAssertEqual(list.directory?.recipients.map(\.id), ["a", "b"])
        XCTAssertEqual(list.directory?.recipients.map(\.unread), [2, 2], "Only the order waits")
        list.isOnScreen = false
        XCTAssertEqual(list.directory?.recipients.map(\.id), ["b", "a"])
        list.isOnScreen = true
        XCTAssertEqual(list.directory?.recipients.map(\.id), ["b", "a"])
        await list.refresh()
        XCTAssertEqual(list.directory?.recipients.map(\.id), ["c"])
    }

    func testEveryMessageHasOneLineAndTroubleIsMarked() async {
        let people = directory(["Maya", "Omar"]), box = Outbox()
        await box.send("1", to: people.chat(people.recipients[0])) { _ in throw VoiceFailure.offline }?.value
        await box.send("2", to: people.chat(people.recipients[0])) { _ in throw VoiceFailure.unconfirmed }?.value
        await box.send("3", to: people.chat(people.recipients[1])) { _ in "Sent to Omar." }?.value
        let doubt = VoiceMemory.Attempt(id: box.items[1].id, key: "k", at: Date(), conversationID: "Maya")
        let card = HandsFreeStore.Card(id: "h", at: Date(), text: "Long", canClear: true, brief: ResultLine(text: "Waiting for your iPhone: Maya."))
        let silent = HandsFreeStore.Card(id: "d", at: Date(), text: "Long", canClear: false)
        let lines = ResultLine.all(said: nil, items: box.items, cards: [card, silent], doubts: [doubt], directory: people)
        XCTAssertEqual(lines.map(\.text), ["Sent to Omar.", "Not confirmed: 1 message to Maya.", "Not sent to Maya. Tap to see why.", "Waiting for your iPhone: Maya."])
        XCTAssertEqual(lines.map(\.isTrouble), [false, true, true, false])
        XCTAssertEqual(ResultLine.all(said: nil, items: [], cards: [], doubts: [], directory: nil), [])
    }
}
