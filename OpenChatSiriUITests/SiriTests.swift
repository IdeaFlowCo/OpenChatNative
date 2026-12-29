import XCTest

/// Feeds text to Siri as if it had been recognized speech. Needs `scripts/fixture-server.py`
/// and FIXTURE_URL. This proves phrase and intent wiring, not speech recognition.
final class SiriTests: XCTestCase {
    private let app = XCUIApplication()
    private let siri = XCUIDevice.shared.siriService

    @MainActor private func start() throws {
        guard let url = ProcessInfo.processInfo.environment["FIXTURE_URL"] else { throw XCTSkip("Set FIXTURE_URL") }
        continueAfterFailure = false
        app.launchArguments = ["--fixture-url", url]
        app.launch()
        XCTAssertTrue(app.staticTexts["Maya Chen"].waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 4) // Let the system index the names.
    }

    @MainActor private func isShown(_ text: String) -> Bool {
        let match = NSPredicate(format: "label CONTAINS[c] %@", text)
        return [siri.staticTexts, siri.buttons, siri.cells, siri.otherElements, siri.textViews]
            .contains { $0.matching(match).firstMatch.exists }
    }

    @MainActor private func say(_ words: String, expecting expected: String, _ name: String) {
        siri.activate(voiceRecognitionText: words)
        var found = false
        for _ in 0..<15 where !found {
            // The system asks once per install before running an app's shortcuts.
            let consent = siri.buttons["Turn On"]
            if consent.exists { capture("siri-consent"); consent.tap() }
            found = isShown(expected)
            if !found { Thread.sleep(forTimeInterval: 1.5) }
        }
        capture(name)
        XCTAssertTrue(found, "Siri never showed “\(expected)” after “\(words)”")
    }

    @MainActor private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name; shot.lifetime = .keepAlways
        add(shot)
        let tree = XCTAttachment(string: siri.debugDescription)
        tree.name = name + "-tree"; tree.lifetime = .keepAlways
        add(tree)
    }

    @MainActor func testReadUnread() throws {
        try start()
        say("Read my OpenChat messages", expecting: "Maya Chen says", "siri-read")
    }

    /// The simulator ends a Siri conversation when a second utterance is injected,
    /// so later turns are covered by ShortcutsTests.
    @MainActor func testNamingAPersonAsksForTheWords() throws {
        try start()
        say("Message Maya Chen in OpenChat", expecting: "What do you want to say", "siri-send")
    }

    @MainActor func testPeopleWhoShareANameAreShownApart() throws {
        try start()
        say("Send a message with OpenChat", expecting: "Alex Kim (alex@sales.example)", "siri-which")
        XCTAssertTrue(isShown("Alex Kim (alex@design.example)"))
    }
}
