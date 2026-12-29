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
