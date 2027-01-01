import XCTest

/// The iPhone's own chat screen: words typed during a send are kept, and a repeat after a lost answer makes one copy.
final class TypingTests: XCTestCase {
    private let app = XCUIApplication()

    @MainActor private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name; shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor func testNewerWordsStayAndALostAnswerMakesOneCopy() async throws {
        guard let url = ProcessInfo.processInfo.environment["FIXTURE_URL"] else { throw XCTSkip("Set FIXTURE_URL") }
        continueAfterFailure = false
        func tell(_ path: String) async throws {
            var request = URLRequest(url: URL(string: url + "/fixture/" + path)!)
            request.httpMethod = "POST"
            _ = try await URLSession.shared.data(for: request)
        }
        func copies(_ words: String) async throws -> Int {
            let (data, _) = try await URLSession.shared.data(from: URL(string: url + "/fixture/state")!)
            let state = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            return (state["messages"] as! [[String: Any]]).filter { $0["content"] as? String == words }.count
        }
        let first = "One \(Int.random(in: 1000...9999))", second = "Two \(Int.random(in: 1000...9999))"
        app.launchArguments = ["--fixture-url", url]
        app.launch()
        app.staticTexts["Maya Chen"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["I can do 12:30"].waitForExistence(timeout: 15))
        let field = app.textFields.firstMatch
        field.tap(); field.typeText(first)
        try await tell("slow/12"); try await tell("hush")
        addTeardownBlock { try? await tell("slow"); try? await tell("speak") }
        app.buttons["Send message"].tap()
        field.tap(); field.typeText(second)
        capture("phone-typing-1-sending")
        try await Task.sleep(for: .seconds(14))
        capture("phone-typing-2-lost-answer")
        for button in ["OK"] where app.buttons[button].exists { app.buttons[button].tap() } // 0.5.6 showed an alert.
        XCTAssertEqual(field.value as? String, second, "Newer words must stay")
        XCTAssertTrue(app.staticTexts[first].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'It may already have been sent'")).firstMatch.exists)
        try await tell("speak")
        // The list must say so too.
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Not confirmed: " + first].waitForExistence(timeout: 5))
        capture("phone-typing-3-list")
        app.staticTexts["Maya Chen"].firstMatch.tap()
        try await Task.sleep(for: .seconds(4))
        capture("phone-typing-4-found") // Opening the chat finds the message, and ends the doubt.
        XCTAssertFalse(app.buttons["Try again"].exists)
        XCTAssertEqual(field.value as? String, second, "Leaving the chat must not lose words")
        let count = try await copies(first)
        XCTAssertEqual(count, 1)
    }
}
