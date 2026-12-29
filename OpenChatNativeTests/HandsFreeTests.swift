import WatchConnectivity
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

    override func setUp() { folder = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID())"); clock = Clock(); phone = Phone() }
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
        XCTAssertEqual(result?.spoken, "Your message to Maya Chen ran out of time before your iPhone could send it. Nothing was sent.")
        let calls = await gateway.calls
        XCTAssertEqual(calls, [])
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
        let out = await desk(PhoneVoiceGateway(load: { nil })).handle(approval)
        XCTAssertEqual(out?.outcome, .notSent(.signedOut))
        XCTAssertTrue(out!.spoken.contains("Nothing was sent"))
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
        let calls = await gateway.calls
        XCTAssertEqual(calls, [])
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

    func testDamagedLedgerSendsNothing() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: ledger)
        let gateway = FakeGateway(people)
        let result = await desk(gateway).handle(yes())
        XCTAssertEqual(result?.outcome, .notSent(.storage))
        let calls = await gateway.calls
        XCTAssertEqual(calls, [])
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
        let store = HandsFreeStore(folder: folder), approval = yes()
        try await store.add(approval)
        let waiting = await store.status(now: clock.now), silent = await store.status(now: clock.now + 301)
        XCTAssertEqual(waiting, "Queued on your iPhone for Maya Chen. It isn't sent yet.")
        XCTAssertEqual(silent, "Your iPhone hasn't answered about your message to Maya Chen. Check OpenChat before sending it again.")
        let same = await store.unanswered(yes()), different = await store.unanswered(yes("c1", "Maya Chen", "Other"))
        XCTAssertNotNil(same); XCTAssertNil(different)
        let result = ApprovalResult(id: approval.id, label: approval.label, outcome: .sent)
        let first = await store.finish(result), second = await store.finish(result)
        XCTAssertTrue(first); XCTAssertFalse(second)
        let sent = await store.status(now: clock.now), answered = await store.unanswered(yes())
        XCTAssertEqual(sent, "Sent to Maya Chen."); XCTAssertNil(answered)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        for file in files { XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("On my way")) }
    }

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
}

private extension Approval {
    func renamed(_ id: String) -> Approval {
        Approval(id: id, accountID: accountID, conversationID: conversationID, label: label, text: text, approvedAt: approvedAt)
    }
}
