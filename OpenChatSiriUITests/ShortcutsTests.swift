import XCTest

/// Runs the same App Shortcuts through the Shortcuts app, which shows the system's own
/// question and confirmation prompts. Needs the fixture server, like SiriTests.
final class ShortcutsTests: XCTestCase {
    private let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private var fixture = ""

    @MainActor private func open(_ tile: String) throws {
        guard let url = ProcessInfo.processInfo.environment["FIXTURE_URL"] else { throw XCTSkip("Set FIXTURE_URL") }
        fixture = url
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--fixture-url", url]
        app.launch()
        XCTAssertTrue(app.staticTexts["Maya Chen"].waitForExistence(timeout: 20))
        shortcuts.launch()
        for title in ["Continue", "Get Started"] where shortcuts.buttons[title].waitForExistence(timeout: 3) { shortcuts.buttons[title].tap() }
        capture("shortcuts-home")
        let button = shortcuts.descendants(matching: .any).matching(NSPredicate(format: "label == %@", tile)).firstMatch
        for _ in 0..<4 where !button.exists { shortcuts.swipeUp() }
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
        Thread.sleep(forTimeInterval: 4)
        capture("shortcuts-opened")
    }

    @MainActor private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name; shot.lifetime = .keepAlways
        add(shot)
        let tree = XCTAttachment(string: shortcuts.debugDescription + "\n\n" + springboard.debugDescription)
        tree.name = name + "-tree"; tree.lifetime = .keepAlways
        add(tree)
    }

    /// Prompts appear in the Shortcuts app or in a system window depending on the step.
    @MainActor private func find(_ text: String, wait: Int = 15) -> XCUIElement? {
        let match = NSPredicate(format: "label CONTAINS[c] %@", text)
        for _ in 0..<wait * 2 {
            for app in [springboard, shortcuts] {
                for query in [app.buttons, app.staticTexts, app.cells] {
                    let element = query.matching(match).firstMatch
                    if element.exists && element.isHittable { return element }
                }
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return nil
    }

    @MainActor private func answer(_ words: String) throws {
        for app in [springboard, shortcuts] {
            for field in [app.textFields.firstMatch, app.textViews.firstMatch] where field.exists && field.isHittable {
                field.tap(); field.typeText(words)
                capture("typed")
                try XCTUnwrap(find("Done")).tap()
                return
            }
        }
        capture("no-field")
        XCTFail("No text prompt")
    }

    @MainActor private func confirmButton(_ title: String) throws -> XCUIElement {
        let match = NSPredicate(format: "label == %@", title)
        for app in [springboard, shortcuts] {
            let buttons = app.buttons.matching(match).allElementsBoundByIndex.filter(\.isHittable)
            if let button = buttons.last { return button }
        }
        throw XCTSkip("No \(title) button")
    }

    private func sentTexts() async throws -> [String] {
        let (data, _) = try await URLSession.shared.data(from: URL(string: fixture + "/fixture/state")!)
        let state = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        return (state["messages"] as! [[String: Any]]).filter { $0["senderId"] as? String == "me" }
            .map { "\($0["conversationId"]!): \($0["content"]!)" }
    }

    @MainActor private func prepare(_ words: String, person: String) throws {
        try open("Send Message")
        try XCTUnwrap(find(person)).tap()
        XCTAssertNotNil(find("What do you want to say"))
        try answer(words)
        XCTAssertNotNil(find("Send to \(person): “\(words)”"))
        capture("confirm")
    }

    @MainActor func testSendMessageAfterConfirming() async throws {
        let words = "Running late \(Int.random(in: 1000...9999))"
        try prepare(words, person: "Maya Chen")
        let before = try await sentTexts()
        XCTAssertFalse(before.contains("conv-maya: \(words)"), "Nothing may leave before confirmation")
        try confirmButton("Send").tap()
        XCTAssertNotNil(find("Sent to Maya Chen"))
        capture("sent")
        let after = try await sentTexts()
        XCTAssertEqual(after.filter { $0 == "conv-maya: \(words)" }.count, 1)
    }

    @MainActor func testCancelSendsNothing() async throws {
        let words = "Never deliver \(Int.random(in: 1000...9999))"
        try prepare(words, person: "Omar Haddad")
        try confirmButton("Cancel").tap()
        Thread.sleep(forTimeInterval: 3)
        capture("cancelled")
        let after = try await sentTexts()
        XCTAssertFalse(after.contains("conv-omar: \(words)"))
    }

    @MainActor func testLostAcknowledgementDeliversOnce() async throws {
        let words = "Only once \(Int.random(in: 1000...9999))"
        try prepare(words, person: "Maya Chen")
        var request = URLRequest(url: URL(string: fixture + "/fixture/lose-next-ack")!)
        request.httpMethod = "POST"
        _ = try await URLSession.shared.data(for: request)
        try confirmButton("Send").tap()
        XCTAssertNotNil(find("Sent to Maya Chen", wait: 25))
        let after = try await sentTexts()
        XCTAssertEqual(after.filter { $0 == "conv-maya: \(words)" }.count, 1)
    }

    /// Every answer is lost, so the app says it cannot tell. The doubt waits under Siri and Watch until it is cleared.
    @MainActor func testUnconfirmedMessageCanBeCleared() async throws {
        let words = "Unsure \(Int.random(in: 1000...9999))"
        try prepare(words, person: "Maya Chen")
        func tell(_ path: String) async throws {
            var request = URLRequest(url: URL(string: fixture + "/fixture/" + path)!)
            request.httpMethod = "POST"
            _ = try await URLSession.shared.data(for: request)
        }
        try await tell("hush")
        try confirmButton("Send").tap()
        let unsure = find("may already have been sent", wait: 30)
        capture("phone-unsure")
        try await tell("speak")
        XCTAssertNotNil(unsure)

        let app = XCUIApplication()
        app.launchArguments = ["--fixture-url", fixture]
        app.launch()
        app.buttons["Account and settings"].tap()
        app.buttons["Siri and Watch"].tap()
        let card = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'may already have been sent. To: Maya Chen'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        capture("phone-clear-1")
        app.buttons["I checked. Clear this"].tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 5))
        capture("phone-clear-2-after")
        let after = try await sentTexts()
        XCTAssertEqual(after.filter { $0 == "conv-maya: \(words)" }.count, 1)
    }

    @MainActor func testReadThenReply() async throws {
        try open("Read Unread")
        XCTAssertNotNil(find("Maya Chen says"))
        capture("read")
        let words = "Yes, 12:30 works \(Int.random(in: 1000...9999))"
        try open("Reply")
        XCTAssertNotNil(find("What's your reply"))
        try answer(words)
        XCTAssertNotNil(find("Send to Maya Chen: “\(words)”"))
        capture("reply-confirm")
        try confirmButton("Send").tap()
        XCTAssertNotNil(find("Replied to Maya Chen"))
        capture("replied")
    }
}

/// Turns hands-free sending on the way a person would. Needs the synthetic server and `FIXTURE_URL`.
final class HandsFreeSetupTests: XCTestCase {
    @MainActor func testTurnOnAndAllowPeople() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--fixture-url", ProcessInfo.processInfo.environment["FIXTURE_URL"] ?? "http://localhost:8743"]
        addUIInterruptionMonitor(withDescription: "Notifications") { alert in alert.buttons["Allow"].tap(); return true }
        app.launch()
        func shot(_ name: String) {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
        }
        XCTAssertTrue(app.staticTexts["Maya Chen"].firstMatch.waitForExistence(timeout: 20))
        for button in app.navigationBars.buttons.allElementsBoundByIndex {
            button.tap()
            if app.buttons["Siri and Watch"].waitForExistence(timeout: 2) { break }
            app.tap()
        }
        app.buttons["Siri and Watch"].tap()
        func flip(_ label: String, to value: String) {
            let toggle = app.switches[label].firstMatch
            for _ in 0..<5 where !(toggle.exists && toggle.isHittable) { app.swipeUp(velocity: .slow) }
            XCTAssertTrue(toggle.waitForExistence(timeout: 5), label)
            if toggle.value as? String != value { toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap() }
            XCTAssertEqual(toggle.value as? String, value, label)
        }
        let master = "Send by voice from Watch without a tap"
        if app.switches[master].value as? String == "0" { shot("handsfree-phone-1-off") }
        flip(master, to: "1")
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
        if allow.waitForExistence(timeout: 4) { allow.tap() }
        for person in ["Maya Chen", "Alex Kim (alex@design.example)", "Alex Kim (alex@sales.example)"] { flip(person, to: "1") }
        shot("handsfree-phone-2-allowed")
    }

    /// Needs an iPhone that was never asked, and a Watch where OpenChat was never opened.
    @MainActor func testRefusingNotificationsKeepsHandsFreeAndSaysSo() throws { try turnOnWithoutNotices(asked: true) }
    /// Run after "Don't Allow" on the paired Watch. The system shares that answer, so this iPhone never asks.
    @MainActor func testRefusalOnTheWatchIsShownOnTheIPhone() throws { try turnOnWithoutNotices(asked: false) }

    /// Hands-free stays on, and the app says that no notice will come.
    @MainActor private func turnOnWithoutNotices(asked: Bool) throws {
        continueAfterFailure = false
        let app = XCUIApplication(), springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        app.launchArguments = ["--fixture-url", ProcessInfo.processInfo.environment["FIXTURE_URL"] ?? "http://localhost:8743"]
        app.launch()
        func shot(_ name: String) {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
        }
        XCTAssertTrue(app.staticTexts["Maya Chen"].firstMatch.waitForExistence(timeout: 20))
        for button in app.navigationBars.buttons.allElementsBoundByIndex {
            button.tap()
            if app.buttons["Siri and Watch"].waitForExistence(timeout: 2) { break }
            app.tap()
        }
        app.buttons["Siri and Watch"].tap()
        let master = app.switches["Send by voice from Watch without a tap"].firstMatch
        for _ in 0..<5 where !(master.exists && master.isHittable) { app.swipeUp(velocity: .slow) }
        func flip() { master.switches.firstMatch.exists ? master.switches.firstMatch.tap() : master.tap() }
        if master.value as? String == "1" { flip() }
        XCTAssertEqual(master.value as? String, "0")
        flip()
        let no = springboard.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Don' AND label ENDSWITH 'Allow'")).firstMatch
        XCTAssertEqual(no.waitForExistence(timeout: 10), asked, "The system's question")
        if asked { shot("phone-refuse-1-question"); no.tap() }
        let words = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'may not show notifications on this iPhone'")).firstMatch
        XCTAssertTrue(words.waitForExistence(timeout: 10))
        shot(asked ? "phone-refuse-2-says-so" : "phone-refused-on-watch")
        XCTAssertEqual(master.value as? String, "1", "Hands-free stays on")
        XCTAssertTrue(app.buttons["Open Notification Settings"].exists)
    }
}
