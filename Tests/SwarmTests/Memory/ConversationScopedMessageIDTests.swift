import Foundation
@testable import Swarm
import Testing

@Suite("Conversation-scoped message IDs")
struct ConversationScopedMessageIDTests {
    private let message = MemoryMessage.user("Hello", metadata: ["key": "value"])

    @Test("a message gets one stable row ID per conversation")
    func rowIDs() throws {
        let first = ConversationScopedMessageID.scoped(message, conversationId: "chat-1")
        let again = ConversationScopedMessageID.scoped(message, conversationId: "chat-1")
        let other = ConversationScopedMessageID.scoped(message, conversationId: "chat-2")
        #expect(first.id == again.id)
        #expect(first.id != other.id)
        #expect(first.id != message.id)

        // Stored row IDs must not change between releases.
        let fixed = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        #expect(
            ConversationScopedMessageID.rowID(for: fixed, conversationId: "chat-1").uuidString == "2E14DC35-4A5B-29FA-5A7E-1C5411012778"
        )
    }

    @Test("a stored message comes back unchanged")
    func roundTrip() {
        let stored = ConversationScopedMessageID.scoped(message, conversationId: "chat-1")
        #expect(ConversationScopedMessageID.unscoped(stored) == message)
        #expect(ConversationScopedMessageID.unscoped(message) == message)
    }
}
