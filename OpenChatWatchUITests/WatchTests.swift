import XCTest

/// Runs against the paired iPhone simulator, which must already have been launched with `--fixture-url`.
final class WatchTests: XCTestCase {
    let app = XCUIApplication()

    @MainActor func capture(_ name: String, _ target: XCUIApplication? = nil) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name; shot.lifetime = .keepAlways
        add(shot)
        let tree = XCTAttachment(string: (target ?? app).debugDescription)
        tree.name = name + "-tree"; tree.lifetime = .keepAlways
        add(tree)
    }

    @MainActor func testReviewThenSendThroughThePairedPhone() throws {
        continueAfterFailure = false
        app.launch()
        let maya = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Maya Chen'")).firstMatch
        XCTAssertTrue(maya.waitForExistence(timeout: 25))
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
                let element = window.descendants(matching: .any).matching(match).firstMatch
                if element.exists && element.isHittable { return element }
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return nil
    }

    /// Moves the list by about one row. A swipe can fling past rows in a long list.
    @MainActor private func nudge() {
        let from = shortcuts.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        from.press(forDuration: 0.05, thenDragTo: shortcuts.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)),
                   withVelocity: .slow, thenHoldForDuration: 0.3)
    }

    @MainActor func run(_ action: String) throws {
        continueAfterFailure = false
        app.launch()
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Maya Chen'")).firstMatch.waitForExistence(timeout: 25))
        shortcuts.terminate() // Its list keeps the last scroll position.
        shortcuts.launch()
        Thread.sleep(forTimeInterval: 2)
        for _ in 0..<4 { shortcuts.swipeDown() }
        for target in ["See All", action] {
            var element = find(target, wait: 2)
            for _ in 0..<14 where element == nil { nudge(); element = find(target, wait: 1) }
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
        let person = find("omar@example.com")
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
        // With an earlier message still unanswered, the app must not say that nothing was sent.
        let nothing = find("Nothing was sent.", wait: 3) ?? find("Cancelled. An earlier message may already have been sent.")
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
        XCTAssertTrue(person.waitForExistence(timeout: 12))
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
        return app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: "\n")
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
    }

    @MainActor func testHandsFreeSharedNameThenNoQueuesNothing() throws {
        try startHandsFree("alex@design.example", "Not this one", "watch-handsfree-no")
        let cancel = windows.lazy.compactMap { window in
            ["Cancel", "Don’t Send", "Don't Send", "Close"].lazy.map { window.buttons[$0] }.first { $0.exists && $0.isHittable }
        }.first
        try XCTUnwrap(cancel).tap()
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

    /// Turning hands-free on must not take away the ordinary phrases, or offer someone who is not allowed.
    @MainActor func testBothSetsOfPhrasesAreOffered() throws {
        continueAfterFailure = false
        app.launch()
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Maya Chen'")).firstMatch.waitForExistence(timeout: 25))
        Thread.sleep(forTimeInterval: 3)
        shortcuts.terminate(); shortcuts.launch()
        Thread.sleep(forTimeInterval: 2)
        var seen: Set<String> = []
        for _ in 0..<4 { shortcuts.swipeDown() }
        var all = find("See All", wait: 2)
        for _ in 0..<14 where all == nil { nudge(); all = find("See All", wait: 1) }
        try XCTUnwrap(all).tap()
        Thread.sleep(forTimeInterval: 1)
        for _ in 0..<14 {
            for label in shortcuts.buttons.allElementsBoundByIndex.map(\.label) where label.hasPrefix("Message ") { seen.insert(label) }
            nudge()
        }
        let list = XCTAttachment(string: seen.sorted().joined(separator: "\n")); list.name = "watch-phrases"; list.lifetime = .keepAlways; add(list)
        for person in ["Maya Chen", "Omar Haddad", "Alex Kim (alex@design.example)", "Alex Kim (alex@sales.example)"] {
            XCTAssertTrue(seen.contains("Message \(person) with OpenChat"), person)
            XCTAssertEqual(seen.contains("Message \(person) hands free with OpenChat"), person != "Omar Haddad", person)
        }
    }
}
