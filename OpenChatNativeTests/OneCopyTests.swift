import XCTest
@testable import OpenChatNative

private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func roll(_ chance: Double) -> Bool { Double.random(in: 0..<1, using: &self) < chance }
}

/// A Watch, an iPhone and a server, with every link able to fail.
private final class World: @unchecked Sendable {
    let lock = NSLock()
    var dice: Dice, faulty = true
    /// Lets tries that run together take turns in any order.
    var overlapping = false, trouble = 1.0
    func pause() async {
        guard overlapping else { return }
        let turns = lock.withLock { Int.random(in: 0..<12, using: &dice) }
        for _ in 0..<turns { await Task.yield() }
    }
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var signedInAs = "me", unlocked = true, on = true
    var stored: [VoiceMessage] = [], inFlight: [VoiceMessage] = []
    init(_ seed: UInt64) { dice = Dice(state: seed) }

    func fails(_ chance: Double) -> Bool { lock.withLock { faulty && dice.roll(chance * trouble) } }
    func store(_ message: VoiceMessage) { if !stored.contains(where: { $0.id == message.id }) { stored.append(message) } }
}

@MainActor private struct WorldGateway: VoiceGateway {
    let world: World
    /// The Watch goes through the iPhone, which may be out of reach or locked.
    let fromWatch: Bool
    nonisolated init(world: World, fromWatch: Bool) { self.world = world; self.fromWatch = fromWatch }

    private func enter(_ account: String?) throws {
        if fromWatch {
            if world.fails(0.15) { throw VoiceFailure.phoneUnreachable }
            if !world.unlocked { throw VoiceFailure.phoneLocked }
        }
        if let account, account != world.signedInAs { throw VoiceFailure.accountChanged }
        if world.fails(0.15) { throw VoiceFailure.offline }
    }
    func directory() async throws -> VoiceDirectory {
        await world.pause()
        try enter(nil)
        return VoiceDirectory(accountID: world.signedInAs, accountName: "", recipients: [VoiceRecipient(id: "c1", name: "Maya Chen")])
    }
    func recent(conversationID: String, accountID: String, limit: Int) async throws -> [VoiceMessage] {
        await world.pause()
        try enter(accountID)
        return Array(world.stored.suffix(limit))
    }
    func send(_ request: VoiceSend) async throws {
        await world.pause()
        try enter(request.accountID)
        let message = VoiceMessage(id: request.id, senderID: request.accountID, senderName: "Me", text: request.text, sentAt: world.now)
        if world.fails(0.15) { world.inFlight.append(message); throw VoiceFailure.unconfirmed } // Arrives later.
        world.store(message)
        await world.pause()
        if world.fails(0.25) { throw VoiceFailure.unconfirmed }
    }
    func markRead(conversationID: String, accountID: String) async throws {}
}

/// Someone who wants Maya to get one copy, and believes what the app says.
@MainActor private final class Story {
    let world: World, folder: URL, person = VoiceRecipient(id: "c1", name: "Maya Chen"), words = "On my way"
    var memory: VoiceMemory, store: HandsFreeStore, desk: ApprovalDesk
    var approvals: [Approval] = [], results: [ApprovalResult] = [], log: [String] = []
    var done = false, mustCheck = false, promised = false

    init(_ world: World) {
        self.world = world
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("one-copy-\(UUID())")
        (memory, store, desk) = Self.launch(world, folder)
    }
    static func launch(_ world: World, _ folder: URL) -> (VoiceMemory, HandsFreeStore, ApprovalDesk) {
        (VoiceMemory(url: folder.appendingPathComponent("memory.json")), HandsFreeStore(folder: folder),
         ApprovalDesk(gateway: WorldGateway(world: world, fromWatch: false), ledgerFile: folder.appendingPathComponent("ledger.json"),
                      now: { world.now }) { _ in .init(on: world.on, unlocked: world.unlocked, allowed: ["c1"]) })
    }
    func hear(_ said: String, queuedRoute: Bool) {
        promised = said.contains("will keep only one copy")
        log.append("heard: \(said)")
        if queuedRoute, said.localizedCaseInsensitiveContains("nothing was sent") { XCTFail("Denied: \(log)") }
        // A plain failure while the message is, or may still turn up, in OpenChat, and nobody has said so.
        let denies = said.localizedCaseInsensitiveContains("nothing was sent") || said.localizedCaseInsensitiveContains("not sent")
        if denies, !done, !said.contains("may already have been sent"), !(world.stored + world.inFlight).isEmpty { XCTFail("False denial: \(log)") }
        if said.hasPrefix("Sent to") || said.contains("OpenChat has your message") {
            if world.stored.isEmpty { XCTFail("Claimed a message that is not there: \(log)") }
            done = true
        }
        mustCheck = said.contains("Check OpenChat before") || said.contains("check OpenChat before")
    }
    /// True if the person would send now.
    func wantsToSend() -> Bool {
        if mustCheck, !world.stored.isEmpty { done = true }
        return !done
    }
    func queue() async throws {
        guard wantsToSend() else { return }
        let approval = try await store.queue(Approval(accountID: "me", conversationID: "c1", label: "Maya Chen", text: words, approvedAt: world.now), memory)
        approvals.append(approval); log.append("queued \(approvals.count)")
    }
    func button(evenIfDone: Bool = false) async {
        guard evenIfDone || wantsToSend() else { return }
        log.append("button")
        let world = world, voice = VoiceMessenger(gateway: WorldGateway(world: world, fromWatch: true), memory: memory, now: { world.now })
        do {
            _ = try await voice.directory() // What the app does before it asks anything.
            hear(try await voice.sendConfirmed(words, to: person, accountID: "me").spoken("Maya Chen"), queuedRoute: false)
        } catch { hear((error as! VoiceFailure).spoken, queuedRoute: false) }
    }
    func cancel() async {
        guard !done else { return }
        log.append("cancel")
        hear(await VoiceMessenger(gateway: WorldGateway(world: world, fromWatch: true), memory: memory).cancelled(), queuedRoute: false)
    }
    func deliver(_ index: Int) async {
        log.append("yes \(index + 1) reaches the iPhone")
        guard let result = await desk.handle(approvals[index]) else { return }
        results.append(result)
        if !result.isRepeat { hear(result.spoken, queuedRoute: true) }
    }
    func answer(_ index: Int) async { log.append("result reaches the Watch"); await store.finish(results[index], memory) }
    func ask() async { if let said = await store.status(now: world.now, memory: memory) { hear(said, queuedRoute: true) } }
    func restart() async {
        log.append("restart")
        (memory, store, desk) = Self.launch(world, folder)
        for result in await desk.settleUnfinished() { results.append(result); hear(result.spoken, queuedRoute: true) }
    }
    func check() { if world.stored.count > 1 { XCTFail("\(world.stored.count) copies: \(log)") } }
}

/// Hands-free and the Send button, mixed, with every link failing. One copy, and never a false denial.
@MainActor final class OneCopyTests: XCTestCase {
    /// The yes waits, the button sends the same words, and the yes arrives too late.
    func testLateApprovalDoesNotDenyWhatTheButtonSent() async throws {
        let world = World(0); world.faulty = false
        let story = Story(world)
        try await story.queue()
        await story.button()
        XCTAssertTrue(story.done)
        world.now += 400
        story.done = false // Listen only to what the iPhone says from here on.
        await story.deliver(0); await story.answer(0); await story.ask()
        XCTAssertTrue(story.done, "\(story.log)")
        story.check()
    }

    /// Unknown, repeated a day later and still unknown, and then the iPhone is out of reach.
    func testADoubtDoesNotAge() async throws {
        let people = VoiceDirectory(accountID: "me", accountName: "", recipients: [VoiceRecipient(id: "c1", name: "Maya Chen")])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json"), gateway = FakeGateway(people)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func voice(_ later: TimeInterval) -> VoiceMessenger {
            VoiceMessenger(gateway: gateway, memory: VoiceMemory(url: file), now: { start + later })
        }
        await gateway.set(faults: [.instead(.unconfirmed), .instead(.unconfirmed), .afterStoring, .afterStoring], readsFail: true)
        for later in [0, 90_000] as [TimeInterval] { _ = try? await voice(later).sendConfirmed("ok", to: people.recipients[0], accountID: "me") }
        let stored = await gateway.stored.count
        XCTAssertEqual(stored, 1)
        await gateway.set(directoryFails: .phoneUnreachable)
        for later in [90_060, 180_001, 90_000_000] as [TimeInterval] {
            do { _ = try await voice(later).directory(); XCTFail() } catch {
                XCTAssertTrue((error as! VoiceFailure).spoken.contains("may already have been sent"), "\(later): \(error.localizedDescription)")
            }
            let cancelled = await voice(later).cancelled()
            XCTAssertTrue(cancelled.contains("may already have been sent"), cancelled)
        }
    }

    func testClearingIsTheOnlyOtherWayOut() async throws {
        let world = World(0); world.faulty = false
        let story = Story(world)
        try await story.queue() // Still on its way, so it cannot be cleared yet.
        let id = story.approvals[0].messageID
        let early = await story.store.doubts(now: world.now, story.memory)
        XCTAssertEqual(early.map(\.id), []) // The queue already says that it isn't sent yet.
        await story.store.dismiss([id], now: world.now, story.memory)
        let kept = await story.memory.hasUnsettled()
        XCTAssertTrue(kept)
        world.now += 400
        let late = await story.store.doubts(now: world.now, story.memory)
        XCTAssertEqual(late.map(\.id), [id])
        await story.store.dismiss([id], now: world.now, story.memory)
        let cleared = await story.memory.hasUnsettled()
        XCTAssertFalse(cleared)
        await story.deliver(0); await story.answer(0)
        let said = await story.store.status(now: world.now, memory: story.memory)
        XCTAssertNil(said) // A late answer must not turn a cleared id into a delivered message.
    }

    func testAQueuedMessageThatWasAlsoTriedAnotherWayStaysInDoubt() async throws {
        let world = World(0); world.faulty = false
        let story = Story(world)
        try await story.queue()
        let approval = story.approvals[0]
        _ = try await story.memory.reserve(accountID: approval.accountID, conversationID: approval.conversationID, text: approval.text, now: world.now)
        let shown = await story.store.doubts(now: world.now, story.memory)
        XCTAssertEqual(shown.map(\.id), [approval.messageID])
    }

    func testAFullRecordRefusesNewWordsAndForgetsNothing() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json"), memory = VoiceMemory(url: file)
        func reserve(_ text: String) async throws -> (id: String, tries: Int) {
            try await memory.reserve(accountID: "me", conversationID: "c1", text: text, now: Date())
        }
        let first = try await reserve("0")
        for index in 1..<VoiceMemory.most { _ = try await reserve("\(index)") }
        do { _ = try await reserve("one more"); XCTFail() } catch { XCTAssertEqual(error as? VoiceFailure, .tooManyUnsettled) }
        let again = try await reserve("0")
        XCTAssertEqual(again.id, first.id)
        XCTAssertEqual(again.tries, 2)
    }

    /// The known gap between two devices, written down as a test. Remove the expectation when they share one record.
    func testWatchThenPhoneKeepsOneCopy() async throws {
        let people = VoiceDirectory(accountID: "me", accountName: "", recipients: [VoiceRecipient(id: "c1", name: "Maya Chen")])
        for watchFirst in [true, false] {
            let gateway = FakeGateway(people)
            func voice(_ watch: Bool) -> VoiceMessenger {
                VoiceMessenger(gateway: gateway, memory: VoiceMemory(url: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID())-\(watch).json")))
            }
            await gateway.set(faults: [.afterStoring, .afterStoring], readsFail: true)
            _ = try? await voice(watchFirst).sendConfirmed("ok", to: people.recipients[0], accountID: "me")
            await gateway.set(faults: [])
            _ = try await voice(!watchFirst).sendConfirmed("ok", to: people.recipients[0], accountID: "me")
            let copies = await gateway.stored.count
            XCTExpectFailure("The iPhone and the Watch keep separate records") { XCTAssertEqual(copies, 1) }
        }
    }

    /// Tries of the same words that run together, by the button and hands-free. Whatever is heard last must hold:
    /// if that is “will keep only one copy”, saying the words again must not make a second.
    func testOverlappingTriesKeepThePromise() async throws {
        let count = UInt64(ProcessInfo.processInfo.environment["ONE_COPY_RUNS"] ?? "") ?? 3_000
        var broken = 0, trusts = 0, example = ""
        for seed in 1...count {
            let world = World(seed), story = Story(world)
            defer { try? FileManager.default.removeItem(at: story.folder) }
            world.overlapping = true; world.trouble = 2.2
            var plan = Dice(state: ~seed)
            let buttons = Int.random(in: 1...3, using: &plan), voices = Int.random(in: buttons == 1 ? 1...2 : 0...2, using: &plan)
            if plan.roll(0.3) { await story.button() }
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<buttons { group.addTask { await world.pause(); await story.button() } }
                for _ in 0..<voices {
                    group.addTask { @MainActor in
                        await world.pause()
                        let before = story.approvals.count
                        try? await story.queue()
                        guard story.approvals.count > before else { return }
                        await world.pause()
                        await story.deliver(story.approvals.count - 1)
                        await world.pause()
                        if !story.results.isEmpty { await story.answer(story.results.count - 1) }
                    }
                }
            }
            // A try that starts after an earlier one has finished is a new message, even if “Sent” was not heard yet.
            let before = Set((world.stored + world.inFlight).map(\.id)).count, trusted = story.promised
            world.faulty = false // So that a repeat really goes out.
            for _ in 0..<3 where story.promised { story.log.append("trusts it"); await story.button(evenIfDone: true) }
            world.inFlight.forEach(world.store)
            if trusted { trusts += 1 }
            if trusted, world.stored.count > max(1, before) { broken += 1; example = "\(story.log)" }
        }
        XCTAssertGreaterThan(trusts, Int(count) / 20)
        XCTAssertEqual(broken, 0, "of \(trusts) promises in \(count), such as \(example)")
    }

    func testOverlappingSendsShareOneTry() async throws {
        let people = VoiceDirectory(accountID: "me", accountName: "", recipients: [VoiceRecipient(id: "c1", name: "Maya Chen")])
        let gateway = FakeGateway(people)
        await gateway.setDelay(.milliseconds(50))
        let voice = VoiceMessenger(gateway: gateway, memory: VoiceMemory(url: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json")))
        async let first = voice.sendConfirmed("ok", to: people.recipients[0], accountID: "me")
        async let second = voice.sendConfirmed("ok", to: people.recipients[0], accountID: "me")
        async let other = voice.sendConfirmed("different", to: people.recipients[0], accountID: "me")
        let results = try await [first, second, other]
        XCTAssertEqual(results, [.sent, .sent, .sent])
        let sent = await gateway.sends.map(\.text).sorted()
        XCTAssertEqual(sent, ["different", "ok"])
    }

    /// A device cannot know what another one tried, so a failure speaks only for its own request.
    func testNoFailureSpeaksForAnotherDevice() {
        for failure in [VoiceFailure.signedOut, .phoneUnreachable, .phoneLocked, .offline, .accountChanged, .emptyText,
                        .recipientGone("Maya"), .rejected("No."), .storage, .expired, .handsFreeOff, .unconfirmed, .mayHaveArrived("Why."), .earlierInDoubt("Why.")] {
            XCTAssertFalse(failure.spoken.localizedCaseInsensitiveContains("nothing was sent"), failure.spoken)
        }
    }

    func testEveryRefusalLooksForTheMessageFirst() async throws {
        let refusals: [(String, (World) -> Void)] = [
            ("expired", { $0.now += 400 }), ("locked", { $0.unlocked = false }),
            ("off", { $0.on = false }), ("other account", { $0.signedInAs = "other" }),
        ]
        for (name, refuse) in refusals {
            let world = World(0); world.faulty = false
            let story = Story(world)
            try await story.queue(); await story.button()
            refuse(world)
            await story.deliver(0); await story.answer(0)
            // Another account cannot look, so the iPhone says to check. The Watch knows better.
            let said = await story.store.status(now: world.now, memory: story.memory)
            XCTAssertEqual(said, VoiceMessenger.Delivery.once.spoken("Maya Chen"), name)
            await story.deliver(0) // The same yes again.
            story.check()
        }
    }

    func testRandomFaultsNeverMakeTwoCopies() async throws {
        let count = UInt64(ProcessInfo.processInfo.environment["ONE_COPY_RUNS"] ?? "") ?? 3_000
        var sent = 0
        for seed in 1...count {
            let world = World(seed), story = Story(world)
            defer { try? FileManager.default.removeItem(at: story.folder) }
            var plan = Dice(state: ~seed)
            for _ in 0..<16 {
                switch Int.random(in: 0..<14, using: &plan) {
                case 0, 1: try await story.queue()
                case 2, 3: await story.button()
                case 4, 5: if !story.approvals.isEmpty { await story.deliver(Int.random(in: 0..<story.approvals.count, using: &plan)) }
                case 6, 7: if !story.results.isEmpty { await story.answer(Int.random(in: 0..<story.results.count, using: &plan)) }
                case 8: let step = [30.0, 299, 400, 90_000].randomElement(using: &plan)!; world.now += step; story.log.append("+\(Int(step))s")
                case 9: await story.restart()
                case 10: world.signedInAs = world.signedInAs == "me" ? "other" : "me"; story.log.append("account \(world.signedInAs)")
                case 11: if plan.roll(0.5) { world.unlocked.toggle() } else { world.on.toggle() }; story.log.append("unlocked \(world.unlocked), on \(world.on)")
                case 12: await story.cancel()
                default: await story.ask()
                }
                if plan.roll(0.2), !world.inFlight.isEmpty { world.store(world.inFlight.removeFirst()); story.log.append("late message lands") }
                story.check()
            }
            // Everything works again, and everything late turns up.
            world.faulty = false; world.signedInAs = "me"; world.unlocked = true; world.on = true
            world.inFlight.forEach(world.store); world.inFlight = []
            for index in story.approvals.indices { await story.deliver(index) }
            for index in story.results.indices { await story.answer(index) }
            for _ in 0..<3 { await story.button() }
            XCTAssertTrue(story.done, "Never settled: \(story.log)")
            XCTAssertEqual(world.stored.count, 1, "\(story.log)")
            sent += world.stored.count
            if (testRun?.failureCount ?? 0) > 3 { return XCTFail("Stopped at sequence \(seed)") }
        }
        XCTAssertEqual(sent, Int(count))
    }
}
