import Foundation
import XCTest
@testable import OpenChatNative

final class ChatModelsTests: XCTestCase {
    func testConversationDecodesProductionShapeAndNamesDirectChat() throws {
        let json = #"""
        {
          "id": "conversation-1",
          "type": "direct",
          "title": null,
          "lastMessageAt": "2026-08-23T18:40:12.123Z",
          "lastMessage": {
            "id": "message-1",
            "content": "Hello from OpenChat",
            "senderId": "bob",
            "conversationId": "conversation-1",
            "createdAt": "2026-08-23T18:40:12.123Z"
          },
          "participants": [
            {"user": {"id": "alice", "email": "alice@example.com", "name": "Alice"}, "role": "member"},
            {"user": {"id": "bob", "email": "bob@example.com", "name": "Bob"}, "role": "member"}
          ]
        }
        """#

        let conversation = try JSONDecoder().decode(Conversation.self, from: Data(json.utf8))
        XCTAssertEqual(conversation.displayTitle(currentUserID: "alice"), "Bob")
        XCTAssertEqual(conversation.previewText, "Hello from OpenChat")
        XCTAssertNotEqual(conversation.sortDate, .distantPast)
    }

    func testMessagePageDecodes() throws {
        let json = #"""
        {
          "messages": [
            {
              "id": "message-1",
              "content": "Native SwiftUI",
              "senderId": "alice",
              "conversationId": "conversation-1",
              "messageType": "text",
              "createdAt": "2026-08-23T18:40:12Z",
              "sender": {"id": "alice", "email": "alice@example.com"}
            }
          ],
          "hasMore": false
        }
        """#

        let page = try JSONDecoder().decode(MessagePage.self, from: Data(json.utf8))
        XCTAssertEqual(page.messages.first?.content, "Native SwiftUI")
        XCTAssertFalse(page.hasMore)
    }
}
