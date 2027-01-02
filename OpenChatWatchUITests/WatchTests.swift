import XCTest

/// Runs against the paired iPhone simulator, which must already have been launched with `--fixture-url`.
final class WatchTests: XCTestCase {
    let app = XCUIApplication()
    /// For example `TEST_RUNNER_TEXT_SIZE=UICTContentSizeCategoryAccessibilityXXXL`.
    let textSize = ProcessInfo.processInfo.environment["TEXT_SIZE"]
    override func setUp() async throws {
        await MainActor.run {
            guard let textSize else { return }
            for one in [app, shortcuts] { one.launchArguments += ["-UIPreferredContentSizeCategoryName", textSize] }
        }
    }

    @MainActor func capture(_ name: String, _ target: XCUIApplication? = nil) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name; shot.lifetime = .keepAlways
        add(shot)
        let tree = XCTAttachment(string: (target ?? app).debugDescription)
        tree.name = name + "-tree"; tree.lifetime = .keepAlways
        add(tree)
    }

    /// The synthetic server on this Mac.
    func fixture(_ path: String, _ method: String = "POST") async throws -> Data {
        var request = URLRequest(url: URL(string: "http://localhost:8743/fixture/" + path)!)
        request.httpMethod = method
        return try await URLSession.shared.data(for: request).0
    }
    func copies(_ words: String) async throws -> Int {
        let state = try JSONSerialization.jsonObject(with: await fixture("state", "GET")) as! [String: Any]
        return (state["messages"] as! [[String: Any]]).filter { $0["content"] as? String == words }.count
    }
    @MainActor func send(_ words: String) throws {
        try showMaya().tap()
        try compose(words).tap()
    }
    /// Writes the words in the open conversation and looks at them. Returns Send.
    @MainActor func compose(_ words: String) throws -> XCUIElement {
        let field = app.textFields.firstMatch
        try need(field.waitForExistence(timeout: 15), "The message field")
        Thread.sleep(forTimeInterval: 2)
        for _ in 0..<8 where !field.isHittable { app.swipeUp() }
        field.tap()
        Thread.sleep(forTimeInterval: 2)
        app.typeText(words)
        Thread.sleep(forTimeInterval: 1)
        if app.buttons["Done"].exists { app.buttons["Done"].tap() }
        let send = app.buttons["Send"]
        if !send.waitForExistence(timeout: 5) { app.buttons["Review"].tap() }
        try need(send.waitForExistence(timeout: 5), "The Send button")
        for _ in 0..<4 where !send.isHittable { app.swipeUp(velocity: .slow) }
        return send
    }
    struct Missing: Error, CustomStringConvertible { let description: String }
    /// Ends the test here with a picture and the screen tree. `continueAfterFailure` does not stop an async test.
    @MainActor func need(_ ok: Bool, _ what: String) throws {
        guard !ok else { return }
        capture("missing-" + what.replacingOccurrences(of: " ", with: "-"))
        let screen = app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | ")
        throw Missing(description: "\(what) is not on the Watch. It shows: \(screen)")
    }
    /// Moves a list by about one row. A swipe can fling past rows: on a 40 mm Watch one swipe went from top to bottom.
    @MainActor func nudge(_ target: XCUIApplication) {
        let from = target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        from.press(forDuration: 0.05, thenDragTo: target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)),
                   withVelocity: .slow, thenHoldForDuration: 0.3)
    }
    /// A row below the screen does not exist until the list scrolls to it. Looks down row by row, then again from the top.
    @MainActor func reach(_ element: XCUIElement) {
        for _ in 0..<2 {
            for _ in 0..<14 where !(element.exists && element.isHittable) { nudge(app) }
            if element.exists && element.isHittable { return }
            for _ in 0..<5 { app.swipeDown() }
        }
    }
    @MainActor func showMaya() throws -> XCUIElement {
        let maya = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Maya Chen'")).firstMatch
        if !maya.waitForExistence(timeout: 10) || !maya.isHittable { reach(maya) }
        try need(maya.exists, "Maya Chen")
        return maya
    }
    @MainActor func shown(_ text: String, wait: TimeInterval = 5) -> Bool {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch.waitForExistence(timeout: wait)
    }
    /// The row above the people. Up to 0.5.7 the results stood in the list itself.
    var news: XCUIElement { app.buttons["news"].firstMatch }
    /// From the list of people to what became of every message.
    @MainActor func openResults() {
        guard news.waitForExistence(timeout: 10) else { return }
        for _ in 0..<5 where !news.isHittable { app.swipeDown() }
        news.tap()
        _ = app.navigationBars["Messages"].waitForExistence(timeout: 5)
        Thread.sleep(forTimeInterval: 1)
    }
    @MainActor func back() { app.navigationBars.buttons.firstMatch.tap(); Thread.sleep(forTimeInterval: 1) }
    /// Scrolls through a screen, one picture per page, to check it by eye.
    @MainActor func pages(_ name: String) {
        let count = textSize == nil ? 3 : 6
        for page in 1...count { capture("\(name)-\(page)"); if page < count { app.swipeUp(velocity: .slow); Thread.sleep(forTimeInterval: 1) } }
        for _ in 0..<count + 1 { app.swipeDown() }
    }

    /// The server stores the message but every answer is lost. The doubt must show at once, survive a restart, and
    /// end when the same words are sent again, with one copy.
    @MainActor func testUnconfirmedMessageShowsAndRepeatingKeepsOneCopy() async throws {
        continueAfterFailure = false
        app.launch()
        let words = "Unsure \(Int.random(in: 1000...9999))"
        _ = try await fixture("hush")
        addTeardownBlock { _ = try await self.fixture("speak") }
        try send(words)
        XCTAssertTrue(shown("It may already have been sent", wait: 40))
        capture("watch-unsure-1-thread")
        back()
        capture("watch-unsure-2-list")
        XCTAssertEqual(news.label, "Not confirmed: 1 message to Maya Chen.", "The list must show the doubt without a refresh")
        openResults()
        let card = shown("may already have been sent. To: Maya Chen")
        pages("watch-unsure-2-results")
        XCTAssertTrue(card)
        app.terminate(); app.launch()
        _ = try showMaya()
        openResults()
        XCTAssertTrue(shown("may already have been sent. To: Maya Chen", wait: 25))
        let kept = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch.exists
        capture("watch-unsure-2-restarted")
        XCTAssertTrue(kept, "The words must be there after a restart")
        back()
        _ = try await fixture("speak")
        try send(words)
        XCTAssertTrue(shown("OpenChat has your message to Maya Chen, once", wait: 30))
        capture("watch-unsure-3-once")
        back()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(news.label.contains("Not confirmed"), news.label)
        let count = try await copies(words)
        XCTAssertEqual(count, 1)
    }

    @MainActor func testClearingAnUnconfirmedMessage() async throws {
        continueAfterFailure = false
        app.launch()
        let words = "Cleared \(Int.random(in: 1000...9999))"
        _ = try await fixture("hush")
        addTeardownBlock { _ = try await self.fixture("speak") }
        try send(words)
        XCTAssertTrue(shown("It may already have been sent", wait: 40))
        _ = try await fixture("speak")
        app.terminate(); app.launch()
        _ = try showMaya()
        openResults()
        XCTAssertTrue(shown("may already have been sent. To: Maya Chen", wait: 25))
        Thread.sleep(forTimeInterval: 2)
        pages("watch-clear-1")
        let clear = app.buttons["I checked. Clear this"]
        reach(clear)
        capture("watch-clear-2-button")
        try need(clear.exists, "The clear button")
        clear.tap()
        Thread.sleep(forTimeInterval: 2)
        capture("watch-clear-3-after")
        XCTAssertFalse(shown("may already have been sent", wait: 1))
        XCTAssertFalse(clear.exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch.exists)
    }

    @MainActor func testReviewThenSendThroughThePairedPhone() throws {
        continueAfterFailure = false
        app.launch()
        let maya = try showMaya()
        capture("watch-1-chats")
        maya.tap()
        XCTAssertTrue(app.staticTexts["I can do 12:30"].waitForExistence(timeout: 15))
        capture("watch-2-thread")
        let field = app.textFields.firstMatch
        for _ in 0..<5 where !field.isHittable { app.swipeUp() }
        field.tap()
        Thread.sleep(forTimeInterval: 2)
        capture("watch-3-input")
        app.typeText("On my way")
        Thread.sleep(forTimeInterval: 1)
        capture("watch-4-typed")
        let done = app.buttons["Done"]
        if done.exists { done.tap() }
        let send = app.buttons["Send"]
        if !send.waitForExistence(timeout: 5) { app.buttons["Review"].tap() }
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["On my way"].exists)
        XCTAssertTrue(app.staticTexts["Maya Chen"].exists)
        capture("watch-5-review")
        send.tap()
        XCTAssertTrue(app.staticTexts["Sent to Maya Chen."].waitForExistence(timeout: 20))
        capture("watch-6-sent")
    }

    @MainActor func testBuildDetailsAreReachable() {
        app.launch()
        let about = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'OpenChat '")).firstMatch
        _ = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Maya Chen'")).firstMatch.waitForExistence(timeout: 25)
        for _ in 0..<6 where !(about.exists && about.isHittable) { app.swipeUp() }
        about.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Robin Test'")).firstMatch.waitForExistence(timeout: 5))
        capture("watch-7-about")
        app.swipeUp()
        capture("watch-8-build")
    }

    // MARK: The Watch's own Shortcuts app, which shows the same prompts as Siri

    let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts.watch")
    var windows: [XCUIApplication] { [app, shortcuts, XCUIApplication(bundleIdentifier: "com.apple.Carousel")] }

    @MainActor func find(_ text: String, wait: Int = 12) -> XCUIElement? {
        let match = NSPredicate(format: "label CONTAINS[c] %@", text)
        for _ in 0..<wait * 2 {
            for window in windows {
                let all = window.descendants(matching: .any).matching(match)
                if all.firstMatch.exists, all.firstMatch.isHittable { return all.firstMatch }
                // A row behind an open sheet can match first.
                if let element = all.allElementsBoundByIndex.first(where: \.isHittable) { return element }
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return nil
    }

    @MainActor func run(_ action: String) throws {
        continueAfterFailure = false
        app.launch()
        _ = try showMaya()
        shortcuts.terminate() // Its list keeps the last scroll position.
        shortcuts.launch()
        Thread.sleep(forTimeInterval: 2)
        for _ in 0..<4 { shortcuts.swipeDown() }
        for target in ["See All", action] {
            var element = find(target, wait: 2)
            for _ in 0..<14 where element == nil { nudge(shortcuts); element = find(target, wait: 1) }
            capture("watch-shortcuts-" + target.replacingOccurrences(of: " ", with: ""), shortcuts)
            try XCTUnwrap(element, target).tap()
            Thread.sleep(forTimeInterval: 1)
        }
    }

    @MainActor func snapshot(_ name: String) {
        capture(name)
        let trees = XCTAttachment(string: windows.map(\.debugDescription).joined(separator: "\n\n"))
        trees.name = name + "-all"; trees.lifetime = .keepAlways
        add(trees)
    }

    @MainActor func testShortcutReadsUnreadOnWatch() throws {
        try run("Read Unread")
        let heard = find("says:") ?? find("no unread")
        snapshot("watch-read")
        XCTAssertNotNil(heard)
    }

    @MainActor func testShortcutConfirmsBeforeSendingOnWatch() throws {
        try run("Send Message")
        var person = find("omar@example.com", wait: 4) // Lower when others wrote later.
        for _ in 0..<12 where person == nil { nudge(shortcuts); person = find("omar@example.com", wait: 1) }
        snapshot("watch-send-1-who")
        try XCTUnwrap(person).tap()
        Thread.sleep(forTimeInterval: 3)
        snapshot("watch-send-2-words")
        shortcuts.typeText("Running five late")
        Thread.sleep(forTimeInterval: 1)
        if let done = find("Done", wait: 3) { done.tap() }
        Thread.sleep(forTimeInterval: 4)
        snapshot("watch-send-3-confirm")
        XCTAssertNotNil(find("Running five late", wait: 6))
        let send = windows.lazy.map { $0.buttons["Send"] }.first { $0.exists && $0.isHittable }
        try XCTUnwrap(send).tap()
        let sent = find("Sent to Omar Haddad")
        snapshot("watch-send-4-sent")
        XCTAssertNotNil(sent)
    }

    /// Two people share this name, so the Watch must ask, and leaving the question sends nothing.
    @MainActor func testSharedNameAsksWhoAndCancellingSendsNothing() throws {
        try run("Alex Kim (alex@design.example) with")
        Thread.sleep(forTimeInterval: 3)
        shortcuts.typeText("Lunch today")
        Thread.sleep(forTimeInterval: 1)
        if let done = find("Done", wait: 3) { done.tap() }
        let question = find("Who should get it?")
        snapshot("watch-who-1-choice")
        XCTAssertNotNil(question)
        XCTAssertFalse(app.buttons["Send"].exists)
        try XCTUnwrap(find("alex@design.example")).tap()
        XCTAssertTrue(app.buttons["Don't send"].waitForExistence(timeout: 5))
        snapshot("watch-who-2-review")
        for _ in 0..<4 where !app.buttons["Don't send"].isHittable { app.swipeUp(velocity: .slow) }
        app.buttons["Don't send"].tap()
        // With an earlier message still unanswered, the app must say so.
        let nothing = find("Cancelled. This message was not sent.", wait: 3) ?? find("Cancelled. An earlier message may already have been sent.")
        snapshot("watch-who-3-cancelled")
        XCTAssertNotNil(nothing)
    }
}

/// Hands-free sending. Needs `HandsFreeSetupTests` to have run on the paired iPhone simulator.
/// The simulator does not deliver transferUserInfo, so these stop at "Queued".
extension WatchTests {
    @MainActor private func startHandsFree(_ who: String, _ words: String, _ name: String) throws {
        try run("Hands-Free")
        let person = shortcuts.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND NOT label CONTAINS 'hands free'", who)).firstMatch
        for _ in 0..<4 where !person.waitForExistence(timeout: 3) { shortcuts.swipeUp(velocity: .slow) }
        XCTAssertTrue(person.exists)
        snapshot(name + "-1-who")
        for _ in 0..<4 where !person.isHittable { shortcuts.swipeUp(velocity: .slow) }
        person.tap()
        Thread.sleep(forTimeInterval: 3)
        snapshot(name + "-2-words")
        shortcuts.typeText(words)
        Thread.sleep(forTimeInterval: 1)
        if let done = find("Done", wait: 3) { done.tap() }
        let question = shortcuts.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "“" + words + "”")).firstMatch.waitForExistence(timeout: 12)
        Thread.sleep(forTimeInterval: 1)
        snapshot(name + "-3-confirm")
        XCTAssertTrue(question)
        XCTAssertNotEqual(app.state, .runningForeground, "The app must stay behind the question")
    }
    @MainActor private func status() -> String {
        app.launch()
        Thread.sleep(forTimeInterval: 3)
        openResults()
        return (app.staticTexts.allElementsBoundByIndex + app.buttons.allElementsBoundByIndex).map(\.label).joined(separator: "\n")
    }

    @MainActor func testHandsFreeYesQueuesAndNeverSaysSent() throws {
        try startHandsFree("Maya Chen", "Leaving now", "watch-handsfree-yes")
        let send = windows.lazy.map { $0.buttons["Send"] }.first { $0.exists && $0.isHittable }
        try XCTUnwrap(send).tap()
        let queued = find("Queued on your iPhone")
        snapshot("watch-handsfree-yes-4-queued")
        XCTAssertNotNil(queued)
        XCTAssertNil(find("Sent to", wait: 1))
        let text = status()
        snapshot("watch-handsfree-yes-5-app")
        XCTAssertTrue(text.contains("for Maya Chen. It isn't sent yet."), text)
        XCTAssertFalse(text.contains("may already have been sent"), "Still on its way: " + text)
    }

    @MainActor func testHandsFreeSharedNameThenNoQueuesNothing() throws {
        try startHandsFree("alex@design.example", "Not this one", "watch-handsfree-no")
        func cancel() -> XCUIElement? {
            windows.lazy.compactMap { window in
                ["Cancel", "Don’t Send", "Don't Send"].lazy.map { window.buttons[$0] }.first { $0.exists && $0.isHittable }
            }.first
        }
        // With large text, Cancel is below the edge of the screen.
        for _ in 0..<6 where cancel() == nil { nudge(shortcuts) }
        snapshot("watch-handsfree-no-3-cancel")
        try XCTUnwrap(cancel()).tap()
        Thread.sleep(forTimeInterval: 2)
        snapshot("watch-handsfree-no-4-after")
        XCTAssertFalse(status().contains("Queued on your iPhone for Alex Kim"))
    }

    @MainActor func testHandsFreeNoAnswerQueuesNothing() throws {
        try startHandsFree("alex@sales.example", "Unanswered", "watch-handsfree-silent")
        Thread.sleep(forTimeInterval: 45)
        snapshot("watch-handsfree-silent-4-after")
        shortcuts.terminate()
        XCTAssertFalse(status().contains("Queued on your iPhone for Alex Kim"))
    }

    @MainActor func testStatusQuestionAnswersWithoutOpeningTheApp() throws {
        try run("Did It Send?")
        let answer = shortcuts.staticTexts.matching(NSPredicate(format: "label CONTAINS 'iPhone' OR label CONTAINS 'hands-free today'")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 12))
        snapshot("watch-handsfree-status")
        XCTAssertFalse(answer.label.contains("Sent to"))
        XCTAssertNotEqual(app.state, .runningForeground)
    }

    private var carousel: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.Carousel") }
    /// "Don't Allow", while the system asks about notifications. The button starts below the edge of a 40 mm screen.
    @MainActor private func question() -> XCUIElement? {
        let no = carousel.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Don' AND label ENDSWITH 'Allow'")).firstMatch
        return no.exists ? no : nil
    }
    @MainActor private func awaitQuestion(_ seconds: TimeInterval) -> XCUIElement? {
        let end = Date(timeIntervalSinceNow: seconds)
        while Date() < end { if let found = question() { return found }; RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5)) }
        return nil
    }
    @MainActor private func refuse(_ no: XCUIElement, _ name: String) throws {
        for _ in 0..<6 where !no.isHittable { nudge(carousel) }
        snapshot(name)
        try need(no.isHittable, "A Don't Allow button that can be tapped")
        no.tap()
    }

    /// Needs a Watch that was never asked, with hands-free on. While the question is open the link to the iPhone is down,
    /// so the people must be there before it comes, and refusing must leave them there. Refresh is never touched.
    @MainActor func testFreshWatchLoadsPeopleBeforeAskingAndKeepsThemAfterNo() async throws {
        let maya = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Maya Chen'")).firstMatch
        app.launch()
        let asked = awaitQuestion(60)
        snapshot("watch-ask-1-question")
        guard let asked else { return try need(false, "The system's question (is this Watch fresh?)") }
        XCTAssertTrue(maya.exists, "The people must be loaded before the question comes")
        XCTAssertFalse(shown("can't reach", wait: 1))
        try await Task.sleep(for: .seconds(8)) // Longer than the app waits for the link.
        try refuse(asked, "watch-ask-1-question-buttons")
        try await Task.sleep(for: .seconds(3))
        snapshot("watch-ask-2-refused")
        XCTAssertNil(question())
        try need(maya.exists, "Maya Chen after Don't Allow")
        try showMaya().tap()
        try need(app.staticTexts["I can do 12:30"].waitForExistence(timeout: 15), "Her messages after Don't Allow")
        snapshot("watch-ask-3-thread")
        app.terminate(); app.launch()
        _ = try showMaya()
        try await Task.sleep(for: .seconds(4))
        snapshot("watch-ask-4-opened-again")
        XCTAssertNil(question(), "Asked once only")
    }

    /// Run after the test above, on the same Watch. No notice can come, so the words after the yes must say so.
    @MainActor func testHandsFreeStillQueuesAfterRefusingNotifications() throws {
        try startHandsFree("Maya Chen", "Leaving now", "watch-refused")
        let send = windows.lazy.map { $0.buttons["Send"] }.first { $0.exists && $0.isHittable }
        try XCTUnwrap(send).tap()
        let queued = find("Queued on your iPhone")
        snapshot("watch-refused-4-queued")
        XCTAssertNotNil(queued)
        XCTAssertNotNil(find("Notifications aren't allowed on this Watch", wait: 2))
        let text = status()
        snapshot("watch-refused-5-app")
        XCTAssertTrue(text.contains("for Maya Chen. It isn't sent yet."), text)
    }

    /// The first try fails. Coming back to the app must try again, without Refresh, and an old list must say that it is old.
    @MainActor func testPeopleComeBackWhenTheAppBecomesActive() async throws {
        let maya = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Maya Chen'")).firstMatch
        let old = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'List from'")).firstMatch
        func lists() async throws -> Int {
            let state = try JSONSerialization.jsonObject(with: await fixture("state", "GET")) as! [String: Any]
            return (state["log"] as! [String]).filter { $0.hasPrefix("GET /api/chat/conversations") && !$0.contains("messages") }.count
        }
        func leaveAndReturn(after seconds: Double) async throws {
            XCUIDevice.shared.press(.home)
            try await Task.sleep(for: .seconds(seconds))
            XCTAssertNotEqual(app.state, .runningForeground)
            app.activate()
        }
        _ = try await fixture("shut")
        addTeardownBlock { _ = try await self.fixture("open") }
        app.launch()
        let problem = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'offline' OR label CONTAINS 'reach'")).firstMatch
        try need(problem.waitForExistence(timeout: 40), "The problem")
        capture("watch-back-1-no-list")
        XCTAssertFalse(maya.exists)
        let before = try await lists()
        try await Task.sleep(for: .seconds(20))
        let waited = try await lists()
        XCTAssertEqual(waited, before, "An app left open must not keep asking")

        _ = try await fixture("open")
        try await leaveAndReturn(after: 3)
        let back = maya.waitForExistence(timeout: 25)
        capture("watch-back-2-returned")
        try need(back, "Maya Chen after coming back")
        XCTAssertFalse(old.exists)

        try await leaveAndReturn(after: 65)
        let marked = old.waitForExistence(timeout: 10)
        capture("watch-back-3-old-list")
        try need(marked, "The age of a list from before")
        // Omar writes, which makes him the newest. Nobody may move under a finger.
        let omar = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Omar Haddad'")).firstMatch, place = maya.frame
        XCTAssertLessThan(place.minY, omar.frame.minY)
        _ = try await fixture("say/conv-omar")
        old.tap()
        let gone = old.waitForNonExistence(timeout: 20)
        capture("watch-back-4-refreshed")
        XCTAssertTrue(gone)
        XCTAssertEqual(maya.frame, place)
        XCTAssertTrue(omar.label.contains("unread"), "The refresh must have brought Omar's message: " + omar.label)
        XCTAssertLessThan(place.minY, omar.frame.minY)
        // Out of sight, the newest may come first.
        try await leaveAndReturn(after: 3)
        XCTAssertTrue(omar.waitForExistence(timeout: 10))
        XCTAssertLessThan(omar.frame.minY, maya.frame.minY)
        capture("watch-back-5-newest-first")
    }

    /// Not a check of the app. Answers the question about notifications with "Don't Allow", so that it cannot cover other tests.
    @MainActor func testSetupAnswersTheNotificationQuestion() throws {
        app.launch()
        let asked = awaitQuestion(15)
        snapshot("watch-setup-1-question")
        guard let asked else { return }
        try refuse(asked, "watch-setup-1-question-buttons")
        Thread.sleep(forTimeInterval: 3)
        snapshot("watch-setup-2-answered")
        XCTAssertNil(question())
    }

    /// Turning hands-free on must not take away the ordinary phrases, or offer someone who is not allowed.
    @MainActor func testBothSetsOfPhrasesAreOffered() throws {
        continueAfterFailure = false
        app.launch()
        _ = try showMaya()
        Thread.sleep(forTimeInterval: 3)
        shortcuts.terminate(); shortcuts.launch()
        Thread.sleep(forTimeInterval: 2)
        var seen: Set<String> = []
        for _ in 0..<4 { shortcuts.swipeDown() }
        var all = find("See All", wait: 2)
        for _ in 0..<14 where all == nil { nudge(shortcuts); all = find("See All", wait: 1) }
        try XCTUnwrap(all).tap()
        Thread.sleep(forTimeInterval: 1)
        for _ in 0..<14 {
            for label in shortcuts.buttons.allElementsBoundByIndex.map(\.label) where label.hasPrefix("Message ") { seen.insert(label) }
            nudge(shortcuts)
        }
        let list = XCTAttachment(string: seen.sorted().joined(separator: "\n")); list.name = "watch-phrases"; list.lifetime = .keepAlways; add(list)
        for person in ["Maya Chen", "Omar Haddad", "Alex Kim (alex@design.example)", "Alex Kim (alex@sales.example)"] {
            XCTAssertTrue(seen.contains("Message \(person) with OpenChat"), person)
            XCTAssertEqual(seen.contains("Message \(person) hands free with OpenChat"), person != "Omar Haddad", person)
        }
    }
}
