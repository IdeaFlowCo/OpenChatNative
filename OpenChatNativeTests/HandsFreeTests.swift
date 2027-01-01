#if os(iOS)
import WatchConnectivity
#endif
import XCTest
@testable import OpenChatNative

private final class Clock: @unchecked Sendable {
    private let lock = NSLock(); private var value = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
}
private final class Phone: @unchecked Sendable {
    var on = true, unlocked = true, allowed: Set<String> = ["c1", "c3", "c4"]
}

/// Everything after the yes. Payloads enter where the system would deliver them, because
/// transferUserInfo is not supported in the simulator.
final class HandsFreeTests: XCTestCase {
    private let maya = VoiceRecipient(id: "c1", name: "Maya Chen", detail: "maya.chen@example.com")
    private let alexA = VoiceRecipient(id: "c3", name: "Alex Kim", detail: "alex@design.example")
    private let alexB = VoiceRecipient(id: "c4", name: "Alex Kim", detail: "alex@sales.example")
    private let group = VoiceRecipient(id: "g1", name: "Lunch", isGroup: true)
    private var folder: URL!, clock = Clock(), phone = Phone()

    override func setUp() { reset() }
    private func reset() { folder = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID())"); clock = Clock(); phone = Phone() }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private var people: VoiceDirectory { VoiceDirectory(accountID: "me", accountName: "Robin", recipients: [maya, alexA, alexB, group]) }
    private var ledger: URL { folder.appendingPathComponent("ledger.json") }
    private func desk(_ gateway: any VoiceGateway) -> ApprovalDesk {
        ApprovalDesk(gateway: gateway, ledgerFile: ledger, now: { [clock] in clock.now }) { [phone] _ in
            .init(on: phone.on, unlocked: phone.unlocked, allowed: phone.allowed)
        }
    }
    private func yes(_ person: String = "c1", _ label: String = "Maya Chen", _ text: String = "On my way", account: String = "me") -> Approval {
        Approval(accountID: account, conversationID: person, label: label, text: text, approvedAt: clock.now)
    }

    func testApprovedMessageIsSentOnceWithItsOwnID() async {
        let gateway = FakeGateway(people), approval = yes()
        let result = await desk(gateway).handle(approval)
        XCTAssertEqual(result?.spoken, "Sent to Maya Chen.")
        let sends = await gateway.sends
        XCTAssertEqual(sends, [VoiceSend(id: approval.id, accountID: "me", conversationID: "c1", text: "On my way")])
    }

    func testDeliveredAfterExpirySendsNothingAndSaysSo() async {
        let gateway = FakeGateway(people), approval = yes()
        clock.advance(HandsFree.lifetime + 1)
        let result = await desk(gateway).handle(approval)
        XCTAssertEqual(result?.outcome, .notSent(.expired))
        XCTAssertEqual(result?.spoken, "That took too long. Your iPhone did not send your message to Maya Chen. If you also sent it another way, check OpenChat before you send it again.")
        let sends = await gateway.sends.count
        XCTAssertEqual(sends, 0)
    }

    func testNoSendStartsTooCloseToExpiryOrWithAnInventedDeadline() async throws {
        let gateway = FakeGateway(people), late = yes()
        clock.advance(HandsFree.lifetime - HandsFree.sendTime + 1)
        let nearly = await desk(gateway).handle(late)
        XCTAssertEqual(nearly?.outcome, .notSent(.expired))
        clock.advance(-1000) // The Watch's clock is far ahead of the iPhone's.
        let future = await desk(gateway).handle(late.renamed("future"))
        XCTAssertEqual(future?.outcome, .notSent(.expired))
        var stretched = try JSONSerialization.jsonObject(with: JSONEncoder().encode(yes())) as! [String: Any]
        stretched["expiresAt"] = (stretched["expiresAt"] as! Double) + 3600
        let forged = try JSONDecoder().decode(Approval.self, from: JSONSerialization.data(withJSONObject: stretched))
        let long = await desk(gateway).handle(forged)
        XCTAssertEqual(long?.outcome, .notSent(.expired))
        let sends = await gateway.sends.count
        XCTAssertEqual(sends, 0)
    }

    func testDuplicateDeliveriesSendOnce() async {
        let gateway = FakeGateway(people), approval = yes(), desk = desk(gateway)
        await gateway.setDelay(.milliseconds(80))
        async let first = desk.handle(approval)
        async let second = desk.handle(approval)
        let both = await [first, second].compactMap { $0 }
        XCTAssertEqual(both.map(\.outcome), [.sent]) // The one still working reports, the other stays quiet.
        let later = await desk.handle(approval)
        XCTAssertEqual(later?.isRepeat, true)
        let relaunched = await self.desk(gateway).handle(approval)
        XCTAssertEqual(relaunched?.isRepeat, true)
        XCTAssertEqual(relaunched?.outcome, .sent)
        let sends = await gateway.sends.count
        XCTAssertEqual(sends, 1)
    }

    func testReusedIDWithOtherWordsIsIgnored() async throws {
        let gateway = FakeGateway(people), approval = yes(), desk = desk(gateway)
        _ = await desk.handle(approval)
        let other = Approval(id: approval.id, accountID: "me", conversationID: "c1", label: "Maya Chen", text: "Something else", approvedAt: clock.now)
        let result = await desk.handle(other)
        XCTAssertNil(result)
        let sends = await gateway.sends.count
        XCTAssertEqual(sends, 1)
    }

    func testSignOutOrAnotherAccountBeforeDeliverySendsNothing() async {
        let approval = yes()
        let nobody = FakeGateway(people)
        await nobody.set(faults: [], readsFail: true); await nobody.set(directoryFails: .signedOut)
        let out = await desk(nobody).handle(approval)
        XCTAssertEqual(out?.outcome, .notSent(.signedOut))
        XCTAssertTrue(out!.spoken.contains("Your iPhone did not send"))
        let other = FakeGateway(VoiceDirectory(accountID: "someone-else", accountName: "", recipients: [maya]))
        let switched = await desk(other).handle(yes())
        XCTAssertEqual(switched?.outcome, .notSent(.accountChanged))
        // Signing in again must not bring the old approval back.
        let gateway = FakeGateway(people)
        let again = await desk(gateway).handle(approval)
        XCTAssertEqual(again?.outcome, .notSent(.signedOut))
        let sends = await gateway.sends.count + other.sends.count
        XCTAssertEqual(sends, 0)
    }

    func testSwitchLockAndAllowedListAreCheckedOnThePhone() async {
        let gateway = FakeGateway(people)
        phone.on = false
        let off = await desk(gateway).handle(yes())
        XCTAssertEqual(off?.outcome, .notSent(.handsFreeOff))
        phone.on = true; phone.unlocked = false
        let locked = await desk(gateway).handle(yes())
        XCTAssertEqual(locked?.outcome, .notSent(.phoneLocked))
        phone.unlocked = true; phone.allowed = []
        let removed = await desk(gateway).handle(yes())
        XCTAssertEqual(removed?.outcome, .notSent(.recipientGone("Maya Chen")))
        phone.allowed = ["g1", "c1"]
        let toGroup = await desk(gateway).handle(yes("g1", "Lunch"))
        XCTAssertEqual(toGroup?.outcome, .notSent(.recipientGone("Lunch")))
        let renamed = await desk(gateway).handle(yes("c1", "Maya Patel"))
        XCTAssertEqual(renamed?.outcome, .notSent(.recipientGone("Maya Patel")))
        let sends = await gateway.sends.count
        XCTAssertEqual(sends, 0)
    }

    func testLostAnswerIsCheckedNeverResent() async {
        let gateway = FakeGateway(people)
        await gateway.set(faults: [.afterStoring, .instead(.unconfirmed)])
        let arrived = await desk(gateway).handle(yes())
        XCTAssertEqual(arrived?.outcome, .sent)
        let lost = await desk(gateway).handle(yes("c1", "Maya Chen", "Second"))
        XCTAssertEqual(lost?.outcome, .unknown)
        XCTAssertFalse(lost!.spoken.contains("Nothing was sent"))
        let sends = await gateway.sends.count
        XCTAssertEqual(sends, 2)
    }

    func testStoppedHalfwayIsSettledWithoutSending() async throws {
        let slow = FakeGateway(people), approval = yes()
        await slow.setDelay(.seconds(30))
        let doomed = desk(slow)
        let work = Task { await doomed.handle(approval) }
        while !FileManager.default.fileExists(atPath: ledger.path) { try await Task.sleep(for: .milliseconds(10)) }
        let after = FakeGateway(people)
        let settled = await desk(after).settleUnfinished()
        XCTAssertEqual(settled.map(\.outcome), [.unknown])
        let redelivered = await desk(after).handle(approval)
        XCTAssertEqual(redelivered?.outcome, .unknown)
        let sends = await after.sends.count
        XCTAssertEqual(sends, 0)
        work.cancel()
    }

    func testRecoveryLeavesWorkInProgressAlone() async throws {
        let gateway = FakeGateway(people), desk = desk(gateway), approval = yes()
        await gateway.setDelay(.milliseconds(300))
        async let working = desk.handle(approval)
        while !FileManager.default.fileExists(atPath: ledger.path) { try await Task.sleep(for: .milliseconds(10)) }
        let settled = await desk.settleUnfinished()
        XCTAssertEqual(settled, [])
        let result = await working
        XCTAssertEqual(result?.outcome, .sent)
    }

    func testRecordsFromEarlierVersionsStillWork() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let now = clock.now.timeIntervalSinceReferenceDate
        try Data(#"{"old":{"digest":"d","accountID":"me","conversationID":"c1","label":"Maya Chen","at":\#(now)}}"#.utf8).write(to: ledger)
        let gateway = FakeGateway(people, stored: [VoiceMessage(id: "old", senderID: "me", senderName: "Me", text: "x", sentAt: nil)])
        let settled = await desk(gateway).settleUnfinished()
        XCTAssertEqual(settled.map(\.outcome), [.sent])
        let memory = folder.appendingPathComponent("memory.json")
        try Data(#"{"attempts":[{"id":"a","key":"k","at":0}]}"#.utf8).write(to: memory)
        let fresh = try await VoiceMemory(url: memory).reserve(accountID: "me", conversationID: "c1", text: "hi", now: clock.now)
        XCTAssertEqual(fresh.tries, 1)
    }

    /// Refusing notifications must not promise a warning that cannot come.
    func testQueuedWordsSayWhenTheWatchCannotNotify() {
        XCTAssertEqual(HandsFreeStore.queued("Maya Chen", watchCanNotify: true), HandsFreeStore.queued("Maya Chen"))
        XCTAssertEqual(HandsFreeStore.queued("Maya Chen", watchCanNotify: false),
                       "Queued on your iPhone for Maya Chen. It isn't sent yet. Notifications aren't allowed on this Watch, so open OpenChat later to check.")
    }

    func testDamagedLedgerSendsNothing() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: ledger)
        let gateway = FakeGateway(people)
        let result = await desk(gateway).handle(yes())
        XCTAssertEqual(result?.outcome, .unknown) // This approval may have been used before the damage.
        let sends = await gateway.sends.count
        XCTAssertEqual(sends, 0)
    }

    // MARK: One copy, across tries and across the two ways of sending

    /// What WatchGateway.queue does with the Watch's own record, without the link.
    private func queued(_ memory: VoiceMemory, _ text: String = "On my way") async throws -> Approval {
        var approval = yes("c1", "Maya Chen", text)
        (approval.messageID, approval.tries) = try await memory.reserve(accountID: "me", conversationID: "c1", text: text, now: clock.now)
        return approval
    }

    func testRepeatedApprovalAfterALostAnswerKeepsOneCopy() async throws {
        for failure in [VoiceFailure.offline, .signedOut, .phoneLocked, .expired] {
            reset()
            let watch = VoiceMemory(url: folder.appendingPathComponent("watch.json")), gateway = FakeGateway(people)
            await gateway.set(faults: [.afterStoring], readsFail: true)
            let first = try await queued(watch), lost = await desk(gateway).handle(first)
            XCTAssertEqual(lost?.outcome, .unknown)
            await watch.apply(lost!.outcome, to: first.messageID, tries: first.tries)

            let second = try await queued(watch)
            XCTAssertNotEqual(second.id, first.id)
            XCTAssertEqual(second.messageID, first.messageID)
            switch failure {
            case .phoneLocked: phone.unlocked = false
            case .expired: clock.advance(400)
            default: await gateway.set(directoryFails: failure)
            }
            let down = await desk(gateway).handle(second)
            XCTAssertEqual(down?.outcome, .unknown, "\(failure)")
            XCTAssertFalse(down!.spoken.contains("Nothing was sent"))
            await watch.apply(down!.outcome, to: second.messageID, tries: second.tries)

            phone.unlocked = true
            await gateway.set(directoryFails: nil); await gateway.set(faults: [])
            let third = try await queued(watch), back = await desk(gateway).handle(third)
            XCTAssertEqual(back?.outcome, .once)
            await watch.apply(back!.outcome, to: third.messageID, tries: third.tries)
            let stored = await gateway.stored.count, unsettled = await watch.hasUnsettled()
            XCTAssertEqual(stored, 1, "\(failure)")
            XCTAssertFalse(unsettled)
        }
    }

    /// Lost through the ordinary Send button, then said hands-free, and the other way round.
    func testBothWaysOfSendingShareOneID() async throws {
        let watch = VoiceMemory(url: folder.appendingPathComponent("watch.json")), gateway = FakeGateway(people)
        let clock = clock, button = VoiceMessenger(gateway: gateway, memory: watch, now: { clock.now })
        await gateway.set(faults: [.afterStoring, .afterStoring], readsFail: true)
        _ = try? await button.sendConfirmed("On my way", to: maya, accountID: "me")
        await gateway.set(faults: [])
        let spoken = await desk(gateway).handle(try await queued(watch))
        XCTAssertEqual(spoken?.outcome, .once)

        let waiting = try await queued(watch, "Second") // Queued, and the iPhone has not seen it yet.
        try await button.sendConfirmed("Second", to: maya, accountID: "me")
        let late = await desk(gateway).handle(waiting)
        XCTAssertNotNil(late)
        let stored = await gateway.stored.map(\.text)
        XCTAssertEqual(stored, ["On my way", "Second"])
    }

    func testARefusedFirstApprovalFreesTheWords() async throws {
        let watch = VoiceMemory(url: folder.appendingPathComponent("watch.json"))
        phone.unlocked = false
        let first = try await queued(watch), refused = await desk(FakeGateway(people)).handle(first)
        XCTAssertEqual(refused?.outcome, .notSent(.phoneLocked))
        await watch.apply(refused!.outcome, to: first.messageID, tries: first.tries)
        let next = try await queued(watch)
        XCTAssertFalse(next.isRepeat)
        XCTAssertNotEqual(next.messageID, first.messageID)
    }

    // MARK: What the Watch keeps

    func testWatchListHoldsOnlyAllowedDirectChatsAndTellsNamesakesApart() async throws {
        let store = HandsFreeStore(folder: folder)
        await store.save(HandsFreeNames(allowed: ["c1", "c3", "g1"], from: people))
        let names = try await store.names()
        XCTAssertEqual(names.directory.recipients.map(\.id), ["c1", "c3"])
        // The other Alex is not allowed, yet the label still says which Alex this is.
        XCTAssertEqual(names.label(alexA), "Alex Kim (alex@design.example)")
        await store.save(HandsFreeNames(allowed: ["c3", "c4"], from: people))
        let both = try await store.names().directory
        XCTAssertEqual(both.matches("Alex Kim").map(\.id), ["c3", "c4"])
        await store.save(.off)
        do { _ = try await store.names(); XCTFail() } catch { XCTAssertEqual(error as? VoiceFailure, .handsFreeOff) }
    }

    func testWatchNeverSaysSentBeforeTheAnswer() async throws {
        let store = HandsFreeStore(folder: folder)
        var approval = yes()
        let memory = VoiceMemory(url: folder.appendingPathComponent("watch.json"))
        approval = try await store.queue(approval, memory)
        let waiting = await store.status(now: clock.now, memory: memory), silent = await store.status(now: clock.now + 301, memory: memory)
        XCTAssertEqual(waiting, "Queued on your iPhone for Maya Chen. It isn't sent yet.")
        XCTAssertEqual(silent, HandsFreeStore.noAnswer("Maya Chen"))
        XCTAssertFalse(silent!.contains("Nothing was sent"))
        let result = ApprovalResult(id: approval.id, label: approval.label, outcome: .sent)
        let first = await store.finish(result, memory), second = await store.finish(result, memory)
        XCTAssertTrue(first); XCTAssertFalse(second)
        let sent = await store.status(now: clock.now, memory: memory)
        XCTAssertEqual(sent, "Sent to Maya Chen.")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        for file in files { XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("On my way")) }
    }

    #if os(iOS)
    /// The real delegate, the real settings, delivered twice.
    @MainActor func testSystemDeliveryReachesTheDesk() async throws {
        let defaults = UserDefaults.standard, session = WCSession.default, appDelegate = session.delegate
        let before = (defaults.object(forKey: HandsFree.switchKey), defaults.object(forKey: HandsFree.allowedKey("me")))
        defer {
            defaults.set(before.0, forKey: HandsFree.switchKey); defaults.set(before.1, forKey: HandsFree.allowedKey("me"))
            session.delegate = appDelegate
        }
        let gateway = FakeGateway(people), relay = PhoneWatchRelay(gateway: gateway)
        func deliver(_ text: String) throws {
            let approval = Approval(accountID: "me", conversationID: "c1", label: "Maya Chen", text: text, approvedAt: Date())
            let payload = [HandsFree.approvalField: try JSONEncoder().encode(approval)]
            relay.session(session, didReceiveUserInfo: payload); relay.session(session, didReceiveUserInfo: payload)
        }
        defaults.removeObject(forKey: HandsFree.switchKey)
        try deliver("While off")
        try await Task.sleep(for: .seconds(1))
        let whileOff = await gateway.sends.count
        XCTAssertEqual(whileOff, 0)
        defaults.set(true, forKey: HandsFree.switchKey); defaults.set(["c1"], forKey: HandsFree.allowedKey("me"))
        try deliver("While on")
        try await Task.sleep(for: .seconds(1))
        let sends = await gateway.sends.map(\.text)
        XCTAssertEqual(sends, ["While on"])
    }
    #endif
}

private extension Approval {
    func renamed(_ id: String) -> Approval {
        Approval(id: id, accountID: accountID, conversationID: conversationID, label: label, text: text, approvedAt: approvedAt)
    }
}
