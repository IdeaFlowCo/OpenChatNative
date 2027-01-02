import XCTest

/// Every confirmed message ends in a visible state that is true for that message, and no words are lost.
/// Most of these fail on 0.5.6 (10d392e), with the same test server.
extension WatchTests {
    @MainActor private func arrives(_ words: String, within seconds: Int = 40) async throws -> Bool {
        for _ in 0..<seconds { if try await copies(words) == 1 { return true }; try await Task.sleep(for: .seconds(1)) }
        return false
    }
    @MainActor private func scroll(to element: XCUIElement) {
        for _ in 0..<8 where !(element.exists && element.isHittable) { nudge(app) }
    }
    private func words(_ start: String) -> String { "\(start) \(Int.random(in: 1000...9999))" }

    /// The first send takes about twenty seconds. The second message is confirmed meanwhile, or as soon as that is allowed.
    @MainActor func testASecondMessageDuringARunningSend() async throws {
        let first = words("One"), second = words("Two")
        addTeardownBlock { _ = try await self.fixture("slow") }
        app.launch()
        try showMaya().tap()
        let send = try compose(first)
        _ = try await fixture("slow/9,9,6")
        send.tap()
        try need(shown("Sending", wait: 4) || app.activityIndicators.firstMatch.exists, "A sign that it is sending")
        let again = try compose(second)
        capture("watch-two-1-review-while-sending")
        let off = !again.isEnabled, reason = shown("Still sending your message to Maya Chen", wait: 1)
        let end = Date(timeIntervalSinceNow: 50)
        while !again.isEnabled, Date() < end { try await Task.sleep(for: .seconds(1)) }
        capture("watch-two-2-review-after")
        again.tap()
        let arrived = try await arrives(second)
        try await Task.sleep(for: .seconds(2))
        capture("watch-two-3-thread")
        XCTAssertTrue(arrived, "The second message was confirmed, and it is not in OpenChat")
        XCTAssertTrue(off && reason, "Send must be off, and say why, while another message is being sent")
        XCTAssertTrue(shown("Sent to Maya Chen", wait: 10))
        let copiesOfFirst = try await copies(first)
        XCTAssertEqual(copiesOfFirst, 1)
    }

    /// The list is lost while a conversation is open. The review must still say which Alex Kim, and the yes must count.
    @MainActor func testSendingAfterThePeopleListIsLost() async throws {
        let first = words("Before"), second = words("After")
        addTeardownBlock { _ = try await self.fixture("open") }
        _ = try await fixture("say/conv-alex-1")
        app.launch()
        _ = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Maya Chen'")).firstMatch.waitForExistence(timeout: 25)
        let alex = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Alex Kim' AND label CONTAINS 'design'")).firstMatch
        reach(alex)
        try need(alex.exists, "Alex Kim of design")
        alex.tap()
        try compose(first).tap()
        try need(shown("Sent to Alex Kim (alex@design.example)", wait: 20), "The first result")
        _ = try await fixture("shut")
        let mark = app.buttons["Mark read"]
        scroll(to: mark)
        try need(mark.exists, "Mark read")
        mark.tap()
        try await Task.sleep(for: .seconds(12))
        pages("watch-lost-1-thread")
        let load = app.buttons["Load people"].exists
        let send = try compose(second)
        capture("watch-lost-2-review")
        // The heading of the review itself. Older lines behind it also hold the email.
        let named = app.staticTexts.matching(NSPredicate(format: "label == 'Alex Kim (alex@design.example)'")).allElementsBoundByIndex.contains(where: \.isHittable)
        send.tap()
        try await Task.sleep(for: .seconds(1))
        let stale = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Sent to'")).count
        let arrived = try await arrives(second, within: 20)
        try await Task.sleep(for: .seconds(2))
        capture("watch-lost-3-result")
        XCTAssertTrue(named, "The review must keep the email")
        XCTAssertTrue(arrived, "Confirmed, and lost without a word")
        XCTAssertTrue(shown("Sent to Alex Kim (alex@design.example)", wait: 5))
        XCTAssertFalse(shown("This request was not sent", wait: 1), "Beside a true “Sent”, this is a contradiction")
        XCTAssertTrue(load, "A way to load the people again")
        XCTAssertLessThanOrEqual(stale, 1)

        _ = try await fixture("open")
        let again = app.buttons["Load people"]
        scroll(to: again)
        again.tap()
        XCTAssertTrue(again.waitForNonExistence(timeout: 20))
    }

    /// OpenChat refuses one message and takes the next one. The first one keeps its words and its own line.
    @MainActor func testARefusedMessageKeepsItsWords() async throws {
        let first = words("Refused"), second = words("Taken")
        app.launch()
        try showMaya().tap()
        let send = try compose(first)
        _ = try await fixture("refuse")
        send.tap()
        try need(shown("Not sent. OpenChat didn't accept that", wait: 20), "The refusal")
        capture("watch-refusal-1")
        let seen = [first, "Not sent. OpenChat didn't accept that"].allSatisfy { text in
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).allElementsBoundByIndex.contains { $0.isHittable && $0.frame.minY > 30 }
        }
        XCTAssertTrue(seen, "The words and the reason must be on the screen without scrolling")
        try compose(second).tap()
        try need(shown("Sent to Maya Chen", wait: 20), "The second result")
        capture("watch-refusal-2")
        XCTAssertTrue(shown(first, wait: 2) && shown("Not sent. OpenChat didn't accept that", wait: 2), "A later message hid the refusal")
        back()
        capture("watch-refusal-3-news")
        openResults()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS 'Not sent'", first)).firstMatch
        try need(row.waitForExistence(timeout: 10), "The refusal in the list")
        capture("watch-refusal-3-list")
        reach(row)
        row.tap()
        let again = app.buttons["Send"]
        try need(again.waitForExistence(timeout: 10), "The Send button")
        XCTAssertTrue(shown(first, wait: 2))
        for _ in 0..<4 where !again.isHittable { app.swipeUp(velocity: .slow) }
        again.tap()
        let arrived = try await arrives(first, within: 20)
        try await Task.sleep(for: .seconds(2))
        capture("watch-refusal-4-sent")
        XCTAssertTrue(arrived)
        XCTAssertFalse(row.exists)
    }

    /// A refused message, and then the system stops the app. The words must be there, and go only after another yes.
    @MainActor func testConfirmedWordsSurviveAStop() async throws {
        let words = words("Kept")
        app.launch()
        try showMaya().tap()
        let send = try compose(words)
        _ = try await fixture("refuse")
        send.tap()
        try need(shown("Not sent. OpenChat didn't accept that", wait: 20), "The refusal")
        app.terminate(); app.launch()
        _ = try showMaya()
        capture("watch-stop-1-list")
        openResults()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS 'Not sent'", words)).firstMatch
        try need(row.waitForExistence(timeout: 10), "The words after a restart")
        capture("watch-stop-2-results")
        try await Task.sleep(for: .seconds(10))
        let early = try await copies(words)
        XCTAssertEqual(early, 0, "Never again without a yes")
        row.tap()
        let again = app.buttons["Send"]
        try need(again.waitForExistence(timeout: 10), "The Send button")
        for _ in 0..<4 where !again.isHittable { app.swipeUp(velocity: .slow) }
        again.tap()
        let arrived = try await arrives(words, within: 20)
        XCTAssertTrue(arrived)
        try await Task.sleep(for: .seconds(2))
        capture("watch-stop-3-sent")
        app.terminate(); app.launch()
        _ = try showMaya()
        capture("watch-stop-4-nothing-left")
        XCTAssertFalse(news.label.contains("Not sent"), news.label)
    }

    /// Two groups with one name, and two names that sound the same.
    @MainActor func testTwinsAreShownApartAndAsked() async throws {
        addTeardownBlock { _ = try await self.fixture("plain") }
        _ = try await fixture("twins")
        app.launch()
        _ = try showMaya()
        for (name, detail) in [("Ann Lee", "ann.lee@example.com"), ("Anne Lee", "anne.lee@example.com"),
                               ("Lunch club", "with Maya Chen, Omar Haddad"), ("Lunch club", "with Alex Kim, Priya Shah")] {
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", name, detail)).firstMatch
            reach(row)
            capture("watch-twins-1-\(detail.prefix(9))")
            XCTAssertTrue(row.exists, "\(name), \(detail)")
        }
        try run("Send Message")
        var ann = find("ann.lee@example.com", wait: 4)
        for _ in 0..<12 where ann == nil { nudge(shortcuts); ann = find("ann.lee@example.com", wait: 1) }
        snapshot("watch-twins-2-who")
        try XCTUnwrap(ann).tap()
        Thread.sleep(forTimeInterval: 3)
        shortcuts.typeText("Hello there")
        Thread.sleep(forTimeInterval: 1)
        if let done = find("Done", wait: 3) { done.tap() }
        let question = find("Who should get it?")
        snapshot("watch-twins-3-question")
        XCTAssertNotNil(question, "Ann Lee and Anne Lee sound the same")
        XCTAssertFalse(app.buttons["Send"].exists)
        try XCTUnwrap(find("anne.lee@example.com")).tap()
        XCTAssertTrue(shown("Anne Lee (anne.lee@example.com)"))
        snapshot("watch-twins-4-review")
    }
}
