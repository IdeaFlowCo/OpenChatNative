import XCTest
@testable import OpenChatNative

/// In-memory OpenChat that can lose acknowledgements.
actor FakeGateway: VoiceGateway {
    var stored: [VoiceMessage] = []
    var calls: [String] = []
    var sends: [VoiceSend] = []
    /// One entry per send: nil delivers, `.afterStoring` delivers then loses the reply, `.instead` never stores.
    enum Fault { case afterStoring, instead(VoiceFailure) }
    var faults: [Fault?] = []
    var readsFail = false
    let people: VoiceDirectory

    init(_ people: VoiceDirectory, stored: [VoiceMessage] = []) { self.people = people; self.stored = stored }
    func set(faults: [Fault?], readsFail: Bool = false) { self.faults = faults; self.readsFail = readsFail }

    private var delay: Duration = .zero
    func setDelay(_ value: Duration) { delay = value }

    func directory() async throws -> VoiceDirectory { try await Task.sleep(for: delay); return people }
    func recent(conversationID: String, accountID: String, limit: Int) async throws -> [VoiceMessage] {
        calls.append("recent")
        if readsFail { throw VoiceFailure.offline }
        return Array(stored.suffix(limit))
    }
    func send(_ request: VoiceSend) async throws {
        calls.append("send"); sends.append(request)
        let fault = faults.isEmpty ? nil : faults.removeFirst()
        if case let .instead(failure)? = fault { throw failure }
        if !stored.contains(where: { $0.id == request.id }) {
            stored.append(VoiceMessage(id: request.id, senderID: request.accountID, senderName: "Me", text: request.text, sentAt: nil))
        }
        if case .afterStoring? = fault { throw VoiceFailure.unconfirmed }
    }
    func markRead(conversationID: String, accountID: String) async throws {}
}

final class VoiceTests: XCTestCase {
    private let maya = VoiceRecipient(id: "c1", name: "Maya Chen", detail: "maya.chen@example.com", unread: 2)
    private let mayaP = VoiceRecipient(id: "c2", name: "Maya Patel", detail: "maya.p@example.com")
    private let alexA = VoiceRecipient(id: "c3", name: "Alex Kim", detail: "alex@design.example")
    private let alexB = VoiceRecipient(id: "c4", name: "alex kim", detail: "alex@sales.example")
    private let jose = VoiceRecipient(id: "c5", name: "José Ruiz")
    private var file: URL!

    override func setUp() { file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json") }
    override func tearDown() { try? FileManager.default.removeItem(at: file) }

    private func directory(_ people: [VoiceRecipient]) -> VoiceDirectory {
        VoiceDirectory(accountID: "me", accountName: "Robin", recipients: people)
    }
    private func messenger(_ gateway: FakeGateway, now: Date = Date()) -> VoiceMessenger {
        VoiceMessenger(gateway: gateway, memory: VoiceMemory(url: file), now: { now })
    }

    // MARK: Names

    func testNamesNeverGuess() {
        let people = directory([maya, mayaP, alexA, alexB, jose])
        XCTAssertEqual(people.matches("maya").map(\.id), ["c1", "c2"])
        XCTAssertEqual(people.matches("Maya Chen").map(\.id), ["c1"])
        XCTAssertEqual(people.matches("Alex Kim").map(\.id), ["c3", "c4"])
        XCTAssertEqual(people.matches("jose").map(\.id), ["c5"])
        XCTAssertEqual(people.matches("may").map(\.id), ["c1", "c2"])
        XCTAssertEqual(people.matches("Priya"), [])
        XCTAssertEqual(people.matches("  "), [])
    }

    func testMononymStaysAmbiguousWithFullName() {
        let mononym = VoiceRecipient(id: "c9", name: "Maya")
        XCTAssertEqual(Set(directory([maya, mononym]).matches("Maya").map(\.id)), ["c1", "c9"])
        XCTAssertEqual(directory([maya, mononym]).soundalikes(of: maya).map(\.id), ["c1"])
    }

    func testNamesakesGetDistinctLabels() {
        let people = directory([maya, alexA, alexB])
        XCTAssertEqual(people.label(maya), "Maya Chen")
        XCTAssertEqual(people.label(alexA), "Alex Kim (alex@design.example)")
        XCTAssertNotEqual(people.label(alexA), people.label(alexB))
        XCTAssertEqual(people.matches("Alex Kim alex sales example").map(\.id), ["c4"])
        XCTAssertEqual(people.matches(people.label(alexA)).map(\.id), ["c3"])
    }

    // MARK: Sending

    func testConfirmationNamesPersonAndWords() {
        XCTAssertEqual(VoiceMessenger.confirmation(label: "Maya Chen", text: "Running late"), "Send to Maya Chen: “Running late”?")
    }

    func testLostAcknowledgementIsFoundWithoutResending() async throws {
        let gateway = FakeGateway(directory([maya]))
        await gateway.set(faults: [.afterStoring])
        try await messenger(gateway).sendConfirmed("Running late", to: maya, accountID: "me")
        let calls = await gateway.calls, stored = await gateway.stored
        XCTAssertEqual(calls, ["send", "recent"])
        XCTAssertEqual(stored.count, 1)
    }

    func testRequestThatNeverArrivedIsResentOnceWithTheSameID() async throws {
        let gateway = FakeGateway(directory([maya]))
        await gateway.set(faults: [.instead(.unconfirmed)])
        try await messenger(gateway).sendConfirmed("Running late", to: maya, accountID: "me")
        let sends = await gateway.sends, stored = await gateway.stored
        XCTAssertEqual(sends.count, 2)
        XCTAssertEqual(Set(sends.map(\.id)).count, 1)
        XCTAssertEqual(stored.count, 1)
    }

    func testSayingItAgainAfterRelaunchDoesNotDuplicate() async throws {
        let gateway = FakeGateway(directory([maya]))
        await gateway.set(faults: [.afterStoring, .afterStoring], readsFail: true)
        do {
            try await messenger(gateway).sendConfirmed("Running late", to: maya, accountID: "me")
            XCTFail("An unconfirmed send must not be reported as sent")
        } catch { XCTAssertEqual(error as? VoiceFailure, .unconfirmed) }
        await gateway.set(faults: [])
        // A new messenger reads the same file, as after a relaunch.
        try await messenger(gateway).sendConfirmed("Running late", to: maya, accountID: "me")
        let stored = await gateway.stored
        XCTAssertEqual(stored.count, 1)
    }

    func testTheSameWordsAfterSuccessAreANewMessage() async throws {
        let gateway = FakeGateway(directory([maya]))
        let voice = messenger(gateway)
        try await voice.sendConfirmed("ok", to: maya, accountID: "me")
        try await voice.sendConfirmed("ok", to: maya, accountID: "me")
        let stored = await gateway.stored
        XCTAssertEqual(stored.count, 2)
    }

    func testDefiniteFailuresAreNotRetried() async {
        for failure in [VoiceFailure.offline, .phoneUnreachable, .phoneLocked, .signedOut, .accountChanged, .rejected("x")] {
            let gateway = FakeGateway(directory([maya]))
            await gateway.set(faults: [.instead(failure)])
            do { try await messenger(gateway).sendConfirmed("hi", to: maya, accountID: "me"); XCTFail() }
            catch { XCTAssertEqual(error as? VoiceFailure, failure) }
            let count = await gateway.sends.count
            XCTAssertEqual(count, 1)
        }
    }

    func testEmptyAndOverlongTextNeverLeaveTheDevice() async {
        let gateway = FakeGateway(directory([maya]))
        for text in ["", " \n ", String(repeating: "a", count: VoiceSend.maximumLength + 1)] {
            do { try await messenger(gateway).sendConfirmed(text, to: maya, accountID: "me"); XCTFail() }
            catch { XCTAssertEqual(error as? VoiceFailure, .emptyText) }
        }
        let count = await gateway.sends.count
        XCTAssertEqual(count, 0)
    }

    func testMemoryFileHoldsNoMessageText() async throws {
        let memory = VoiceMemory(url: file)
        _ = try await memory.reserve(accountID: "me", conversationID: "c1", text: "surprise party", now: Date())
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("surprise"))
    }

    func testUnresolvedSendExpires() async throws {
        let memory = VoiceMemory(url: file), start = Date()
        let first = try await memory.reserve(accountID: "me", conversationID: "c1", text: "ok", now: start)
        let soon = try await memory.reserve(accountID: "me", conversationID: "c1", text: "ok", now: start + 60)
        let later = try await memory.reserve(accountID: "me", conversationID: "c1", text: "ok", now: start + 601)
        XCTAssertEqual(first.id, soon.id)
        XCTAssertTrue(soon.isRepeat)
        XCTAssertNotEqual(first.id, later.id)
    }

    // MARK: Hearing and replying

    private func incoming(_ id: String, _ text: String) -> VoiceMessage {
        VoiceMessage(id: id, senderID: "u1", senderName: "Maya Chen", text: text, sentAt: nil)
    }

    func testReadsOnlyUnreadFromOthersThenReplyMeansThatPerson() async throws {
        let gateway = FakeGateway(directory([]), stored: [incoming("0", "old"), incoming("1", "Lunch?"), incoming("2", "I can do 12:30")])
        let people = directory([maya, mayaP])
        let voice = messenger(gateway)
        let reading = try await voice.read(in: people)
        XCTAssertEqual(reading.spoken, "Maya Chen says: Lunch? Maya Chen says: I can do 12:30.")
        let target = await voice.replyTarget(in: people)
        XCTAssertEqual(target, .one(maya))
    }

    func testReplyAsksAfterHearingSeveralPeople() async throws {
        let other = VoiceRecipient(id: "c7", name: "Omar", unread: 1)
        let gateway = FakeGateway(directory([]), stored: [incoming("1", "Hi")])
        let people = directory([maya, other])
        let voice = messenger(gateway)
        _ = try await voice.read(in: people)
        let target = await voice.replyTarget(in: people)
        XCTAssertEqual(target, .choose([maya, other]))
    }

    func testReplyForgetsAfterTenMinutesAndAcrossAccounts() async throws {
        let gateway = FakeGateway(directory([]), stored: [incoming("1", "Hi")])
        let start = Date()
        _ = try await messenger(gateway, now: start).read(in: directory([maya]))
        let nowRead = directory([VoiceRecipient(id: "c1", name: "Maya Chen")])
        let late = await messenger(gateway, now: start + 601).replyTarget(in: nowRead)
        XCTAssertEqual(late, .nobody)
        let otherAccount = VoiceDirectory(accountID: "someone-else", accountName: "", recipients: nowRead.recipients)
        let switched = await messenger(gateway, now: start).replyTarget(in: otherAccount)
        XCTAssertEqual(switched, .nobody)
    }

    func testNothingUnreadSaysSo() async throws {
        let reading = try await messenger(FakeGateway(directory([]))).read(in: directory([mayaP]))
        XCTAssertEqual(reading.spoken, "You have no unread OpenChat messages.")
    }

    // MARK: Lock, link and server errors

    func testLockedPhoneRefusesTheWatchByDefault() async {
        XCTAssertFalse(LockPolicy.permits(phoneUnlocked: false, allowWhileLocked: false))
        XCTAssertTrue(LockPolicy.permits(phoneUnlocked: false, allowWhileLocked: true))
        let gateway = FakeGateway(directory([maya]))
        let locked = WireResponder(gateway: gateway) { false }
        let send = VoiceSend(id: "a", accountID: "me", conversationID: "c1", text: "hi")
        let reply = await locked.answer(.send(send)), read = await locked.answer(.directory)
        XCTAssertEqual(reply, .failed(.phoneLocked))
        XCTAssertEqual(read, .failed(.phoneLocked))
        let calls = await gateway.calls
        XCTAssertEqual(calls, [])
    }

    func testWireRoundTrip() throws {
        let requests: [WireRequest] = [.directory, .recent(conversationID: "c", accountID: "me", limit: 3),
                                       .send(VoiceSend(id: "a", accountID: "me", conversationID: "c", text: "hé"))]
        for request in requests {
            XCTAssertEqual(try JSONDecoder().decode(WireRequest.self, from: JSONEncoder().encode(request)), request)
        }
        let failed = WireReply.failed(.rejected("no"))
        XCTAssertEqual(try JSONDecoder().decode(WireReply.self, from: JSONEncoder().encode(failed)), failed)
    }

    func testAnotherAccountOnThePhoneCannotSend() async {
        let gateway = PhoneVoiceGateway(load: { StoredSession(token: "t", user: CurrentUser(id: "other", email: nil, name: nil)) })
        do { try await gateway.send(VoiceSend(id: "a", accountID: "me", conversationID: "c1", text: "hi")); XCTFail() }
        catch { XCTAssertEqual(error as? VoiceFailure, .accountChanged) }
    }

    func testServerErrorsSeparateNotSentFromUnknown() {
        XCTAssertEqual(PhoneVoiceGateway.sendFailure(APIError.http(status: 401, message: nil)), .signedOut)
        XCTAssertEqual(PhoneVoiceGateway.sendFailure(APIError.http(status: 404, message: "gone")), .rejected("gone."))
        XCTAssertEqual(PhoneVoiceGateway.sendFailure(APIError.http(status: 500, message: nil)), .unconfirmed)
        XCTAssertEqual(PhoneVoiceGateway.sendFailure(URLError(.timedOut)), .unconfirmed)
        XCTAssertEqual(PhoneVoiceGateway.sendFailure(URLError(.networkConnectionLost)), .unconfirmed)
        XCTAssertEqual(PhoneVoiceGateway.sendFailure(URLError(.notConnectedToInternet)), .offline)
    }

    func testConversationMapsToRecipient() throws {
        let json = #"{"id":"c","type":"direct","title":null,"unreadCount":2,"canPost":false,"participants":[{"user":{"id":"me","name":"Robin"}},{"user":{"id":"u","name":"Maya Chen","email":"m@example.com"}}]}"#
        let recipient = try JSONDecoder().decode(Conversation.self, from: Data(json.utf8)).voiceRecipient(me: "me")
        XCTAssertEqual(recipient, VoiceRecipient(id: "c", name: "Maya Chen", detail: "m@example.com", unread: 2, canPost: false))
    }
}
