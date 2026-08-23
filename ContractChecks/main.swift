import Foundation

let conversationJSON = #"""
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

let conversation = try JSONDecoder().decode(Conversation.self, from: Data(conversationJSON.utf8))
precondition(conversation.displayTitle(currentUserID: "alice") == "Bob")
precondition(conversation.previewText == "Hello from OpenChat")
precondition(conversation.sortDate != .distantPast)

let pageJSON = #"""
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

let page = try JSONDecoder().decode(MessagePage.self, from: Data(pageJSON.utf8))
precondition(page.messages.first?.content == "Native SwiftUI")
precondition(page.hasMore == false)

print("OpenChat API model contract checks passed")
