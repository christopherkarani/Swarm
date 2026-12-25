// ConversationScopedMessageID.swift
// Swarm Framework
//
// Row identity for message stores whose unique ID column spans conversations.

import Foundation

/// Gives a message its own row in every conversation that stores it.
///
/// The SwiftData store has one unique `id` column for all conversations, so saving a
/// message under its own ID moves it out of any other conversation that holds it. The
/// row ID is derived from the conversation and the message instead, and the message's
/// own ID travels in the stored metadata. Both fit the shipped columns, so existing
/// stores open without a migration.
enum ConversationScopedMessageID {
    /// Metadata key that holds the message's own ID. Never visible outside the store.
    static let metadataKey = "swarm.persistence.message_id"

    /// The row ID of a message in a conversation. The same pair always gives the same ID,
    /// so storing a message again updates its row.
    static func rowID(for messageID: UUID, conversationId: String) -> UUID {
        let digest = SwarmSHA256.hash(Data("\(messageID.uuidString)|\(conversationId)".utf8))
        return digest.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }

    /// The message as stored: under its row ID, with its own ID in the metadata.
    static func scoped(_ message: MemoryMessage, conversationId: String) -> MemoryMessage {
        var metadata = message.metadata
        metadata[metadataKey] = message.id.uuidString
        return MemoryMessage(
            id: rowID(for: message.id, conversationId: conversationId),
            role: message.role,
            content: message.content,
            timestamp: message.timestamp,
            metadata: metadata
        )
    }

    /// The original message of a stored one. Rows written before scoping hold the
    /// message under its own ID and come back unchanged.
    static func unscoped(_ stored: MemoryMessage) -> MemoryMessage {
        var metadata = stored.metadata
        guard let value = metadata.removeValue(forKey: metadataKey), let id = UUID(uuidString: value) else {
            return stored
        }
        return MemoryMessage(
            id: id,
            role: stored.role,
            content: stored.content,
            timestamp: stored.timestamp,
            metadata: metadata
        )
    }
}
