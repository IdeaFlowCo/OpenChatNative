import XCTest
@testable import OpenChatNative

@MainActor final class PeopleListTests: XCTestCase {
    private var now = Date(timeIntervalSince1970: 1_800_000_000), tries = 0
    private var answers: [Result<String, VoiceFailure>] = []
    private var during: () async -> Void = {}

    private func make(_ answers: [Result<String, VoiceFailure>]) -> PeopleList {
        self.answers = answers
        return PeopleList(now: { self.now }) {
            self.tries += 1
            await self.during()
            let name = try (self.answers.isEmpty ? .failure(.phoneUnreachable) : self.answers.removeFirst()).get()
            return VoiceDirectory(accountID: "me", accountName: "Robin", recipients: [VoiceRecipient(id: "c1", name: name)])
        }
    }
    private func names(_ list: PeopleList) -> [String]? { list.directory?.recipients.map(\.name) }

    func testComingBackWithoutAListLoadsItOncePerReturn() async {
        let list = make([.failure(.phoneUnreachable), .failure(.phoneUnreachable), .success("Maya")])
        await list.becameActive()
        XCTAssertEqual(tries, 1); XCTAssertNil(list.directory); XCTAssertNotNil(list.problem)
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(tries, 1, "An app left open must not keep asking")
        await list.becameActive()
        XCTAssertEqual(tries, 2)
        await list.becameActive()
        XCTAssertEqual(names(list), ["Maya"]); XCTAssertNil(list.problem); XCTAssertEqual(tries, 3)
        await list.becameActive()
        XCTAssertEqual(tries, 3, "A list that is there is not fetched again")
    }

    func testReturningDuringATryGivesItOneMore() async {
        let list = make([.failure(.phoneUnreachable), .success("Maya")])
        during = { if self.tries == 1 { await list.becameActive(); await list.becameActive() } }
        await list.refresh()
        XCTAssertEqual(tries, 2); XCTAssertEqual(names(list), ["Maya"]); XCTAssertNil(list.problem)

        tries = 0
        let down = make([])
        during = { if self.tries == 1 { await down.becameActive() } }
        await down.refresh()
        XCTAssertEqual(tries, 2, "One more, then it stops"); XCTAssertNotNil(down.problem); XCTAssertFalse(down.loading)
    }

    func testAnOldListSaysSoAndAFailedRefreshRemovesIt() async {
        let list = make([.success("Maya"), .success("Omar"), .failure(.phoneUnreachable)]), first = now
        await list.becameActive()
        now += 30; await list.becameActive()
        XCTAssertNil(list.oldSince)
        now += 60; await list.becameActive()
        XCTAssertEqual(list.oldSince, first); XCTAssertEqual(tries, 1)
        await list.refresh()
        XCTAssertNil(list.oldSince); XCTAssertEqual(names(list), ["Omar"])
        await list.refresh()
        XCTAssertNil(list.directory, "Never the old list after a failure"); XCTAssertNotNil(list.problem)
    }
}
