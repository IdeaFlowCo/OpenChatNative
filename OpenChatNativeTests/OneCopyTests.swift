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
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var signedInAs = "me", unlocked = true, on = true
    var stored: [VoiceMessage] = [], inFlight: [VoiceMessage] = []
    init(_ seed: UInt64) { dice = Dice(state: seed) }

    func fails(_ chance: Double) -> Bool { lock.withLock { faulty && dice.roll(chance) } }
    func store(_ message: VoiceMessage) { if !stored.contains(where: { $0.id == message.id }) { stored.append(message) } }
}

private struct WorldGateway: VoiceGateway {
    let world: World
    /// The Watch goes through the iPhone, which may be out of reach or locked.
    let fromWatch: Bool

    private func enter(_ account: String?) throws {
        if fromWatch {
            if world.fails(0.15) { throw VoiceFailure.phoneUnreachable }
            if !world.unlocked { throw VoiceFailure.phoneLocked }
        }
        if let account, account != world.signedInAs { throw VoiceFailure.accountChanged }
        if world.fails(0.15) { throw VoiceFailure.offline }
    }
    func directory() async throws -> VoiceDirectory {
        try enter(nil)
        return VoiceDirectory(accountID: world.signedInAs, accountName: "", recipients: [VoiceRecipient(id: "c1", name: "Maya Chen")])
    }
    func recent(conversationID: String, accountID: String, limit: Int) async throws -> [VoiceMessage] {
        try enter(accountID)
        return Array(world.stored.suffix(limit))
    }
    func send(_ request: VoiceSend) async throws {
        try enter(request.accountID)
        let message = VoiceMessage(id: request.id, senderID: request.accountID, senderName: "Me", text: request.text, sentAt: world.now)
        if world.fails(0.15) { world.inFlight.append(message); throw VoiceFailure.unconfirmed } // Arrives later.
        world.store(message)
        if world.fails(0.25) { throw VoiceFailure.unconfirmed }
    }
    func markRead(conversationID: String, accountID: String) async throws {}
}

/// Someone who wants Maya to get one copy, and believes what the app says.
private final class Story {
    let world: World, folder: URL, person = VoiceRecipient(id: "c1", name: "Maya Chen"), words = "On my way"
    var memory: VoiceMemory, store: HandsFreeStore, desk: ApprovalDesk
    var approvals: [Approval] = [], results: [ApprovalResult] = [], log: [String] = []
    var done = false, mustCheck = false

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
        log.append("heard: \(said)")
        if queuedRoute, said.localizedCaseInsensitiveContains("nothing was sent") { XCTFail("Denied: \(log)") }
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
    func button() async {
        guard wantsToSend() else { return }
        log.append("button")
        let world = world, voice = VoiceMessenger(gateway: WorldGateway(world: world, fromWatch: true), memory: memory, now: { world.now })
        do { hear(try await voice.sendConfirmed(words, to: person, accountID: "me").spoken("Maya Chen"), queuedRoute: false) }
        catch { hear((error as! VoiceFailure).spoken, queuedRoute: false) }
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
final class OneCopyTests: XCTestCase {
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
                switch Int.random(in: 0..<13, using: &plan) {
                case 0, 1: try await story.queue()
                case 2, 3: await story.button()
                case 4, 5: if !story.approvals.isEmpty { await story.deliver(Int.random(in: 0..<story.approvals.count, using: &plan)) }
                case 6, 7: if !story.results.isEmpty { await story.answer(Int.random(in: 0..<story.results.count, using: &plan)) }
                case 8: let step = [30.0, 299, 400, 90_000].randomElement(using: &plan)!; world.now += step; story.log.append("+\(Int(step))s")
                case 9: await story.restart()
                case 10: world.signedInAs = world.signedInAs == "me" ? "other" : "me"; story.log.append("account \(world.signedInAs)")
                case 11: if plan.roll(0.5) { world.unlocked.toggle() } else { world.on.toggle() }; story.log.append("unlocked \(world.unlocked), on \(world.on)")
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
