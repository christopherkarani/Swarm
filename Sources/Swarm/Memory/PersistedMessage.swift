// PersistedMessage.swift
// Swarm Framework
//
// SwiftData model for persistent message storage.

#if canImport(SwiftData)
    import Foundation
    import Logging
    import SwiftData

    /// SwiftData model for persistent message storage.
    ///
    /// `PersistedMessage` is the database representation of `MemoryMessage`,
    /// enabling long-term storage across app launches.
    ///
    /// ## Usage
    ///
    /// ```swift
    /// let container = try ModelContainer(for: PersistedMessage.self)
    /// let context = ModelContext(container)
    ///
    /// let message = MemoryMessage.user("Hello")
    /// let persisted = PersistedMessage(from: message, conversationId: "chat-123")
    /// context.insert(persisted)
    /// try context.save()
    /// ```
    @Model
    final class PersistedMessage {
        /// Unique row identifier across all conversations.
        ///
        /// See ``ConversationScopedMessageID``. Rows from earlier versions hold the
        /// message's own ID here.
        @Attribute(.unique) var id: UUID

        /// Message role as string (user, assistant, system, tool).
        var role: String

        /// Message content.
        var content: String

        /// Creation timestamp.
        var timestamp: Date

        /// Serialized metadata as JSON string.
        var metadataJSON: String

        /// Conversation/session identifier for grouping messages.
        var conversationId: String

        /// Creates a new persisted message.
        init(
            id: UUID = UUID(),
            role: String,
            content: String,
            timestamp: Date = Date(),
            metadataJSON: String = "{}",
            conversationId: String = "default"
        ) {
            self.id = id
            self.role = role
            self.content = content
            self.timestamp = timestamp
            self.metadataJSON = metadataJSON
            self.conversationId = conversationId
        }

        /// Creates a persisted message from a MemoryMessage.
        convenience init(from message: MemoryMessage, conversationId: String = "default") {
            self.init(
                id: message.id,
                role: message.role.rawValue,
                content: message.content,
                timestamp: message.timestamp,
                metadataJSON: PersistedMessage.metadataJSON(for: message),
                conversationId: conversationId
            )
        }

        /// Converts back to a MemoryMessage.
        func toMemoryMessage() -> MemoryMessage? {
            guard let messageRole = MemoryMessage.Role(rawValue: role) else {
                Log.memory.warning(
                    "Failed to deserialize PersistedMessage: invalid role '\(role)' for message id: \(id)"
                )
                return nil
            }

            let metadata: [String: String]
            if let data = metadataJSON.data(using: .utf8),
               let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
                metadata = decoded
            } else {
                if !metadataJSON.isEmpty, metadataJSON != "{}" {
                    Log.memory.warning(
                        "Failed to deserialize metadata for message \(id), using empty metadata. JSON: \(metadataJSON.prefix(100))"
                    )
                }
                metadata = [:]
            }

            return ConversationScopedMessageID.unscoped(MemoryMessage(
                id: id,
                role: messageRole,
                content: content,
                timestamp: timestamp,
                metadata: metadata
            ))
        }
    }

    // MARK: - Storing

    extension PersistedMessage {
        /// Stores messages in a conversation. The caller saves the context.
        ///
        /// A message the conversation already holds is updated. The same message in
        /// another conversation is left alone.
        static func store(
            _ messages: [MemoryMessage],
            conversationId: String,
            in context: ModelContext
        ) throws {
            // Chunked to keep the ID list of each fetch small.
            for start in stride(from: 0, to: messages.count, by: 100) {
                let chunk = messages[start ..< min(start + 100, messages.count)]
                // Rows from before conversation scoping are under the message's own ID.
                let rowIDs: [UUID] = chunk.flatMap {
                    [$0.id, ConversationScopedMessageID.rowID(for: $0.id, conversationId: conversationId)]
                }
                let existing = FetchDescriptor<PersistedMessage>(
                    predicate: #Predicate { $0.conversationId == conversationId && rowIDs.contains($0.id) }
                )
                var rows: [UUID: PersistedMessage] = [:]
                for row in try context.fetch(existing) {
                    rows[row.id] = row
                }
                for message in chunk {
                    if let row = rows[message.id] {
                        row.update(from: message)
                        continue
                    }
                    let scoped = ConversationScopedMessageID.scoped(message, conversationId: conversationId)
                    if let row = rows[scoped.id] {
                        row.update(from: scoped)
                    } else {
                        let row = PersistedMessage(from: scoped, conversationId: conversationId)
                        context.insert(row)
                        rows[scoped.id] = row
                    }
                }
            }
        }

        private func update(from message: MemoryMessage) {
            role = message.role.rawValue
            content = message.content
            timestamp = message.timestamp
            metadataJSON = PersistedMessage.metadataJSON(for: message)
        }

        private static func metadataJSON(for message: MemoryMessage) -> String {
            guard let data = try? JSONEncoder().encode(message.metadata),
                  let json = String(data: data, encoding: .utf8)
            else { return "{}" }
            return json
        }
    }

    // MARK: - Fetch Descriptors

    extension PersistedMessage {
        /// Fetch descriptor for all conversations (unique conversation IDs).
        static var allConversationsDescriptor: FetchDescriptor<PersistedMessage> {
            FetchDescriptor<PersistedMessage>(
                sortBy: [SortDescriptor(\.conversationId)]
            )
        }

        /// Fetch descriptor for all messages in a conversation, sorted by timestamp.
        static func fetchDescriptor(
            forConversation conversationId: String
        ) -> FetchDescriptor<PersistedMessage> {
            FetchDescriptor<PersistedMessage>(
                predicate: #Predicate { $0.conversationId == conversationId },
                sortBy: [SortDescriptor(\.timestamp, order: .forward)]
            )
        }

        /// Fetch descriptor for recent messages in a conversation.
        static func fetchDescriptor(
            forConversation conversationId: String,
            limit: Int
        ) -> FetchDescriptor<PersistedMessage> {
            var descriptor = FetchDescriptor<PersistedMessage>(
                predicate: #Predicate { $0.conversationId == conversationId },
                sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
            )
            descriptor.fetchLimit = limit
            return descriptor
        }
    }

    // MARK: - Versioned Schema

    /// First shipped SwiftData schema for Swarm memory.
    ///
    /// Existing stores created with `Schema([PersistedMessage.self])` before
    /// versioning share this model shape. Future schema changes must add a new
    /// `VersionedSchema` and a ``MemoryMigrationPlan`` stage.
    @available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
    enum MemorySchemaV1: VersionedSchema {
        static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }

        static var models: [any PersistentModel.Type] {
            [PersistedMessage.self]
        }
    }

    /// Migration plan for SwiftData memory stores.
    ///
    /// Current schema is ``MemorySchemaV1``. Stages are empty until a v2
    /// model change ships.
    @available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
    enum MemoryMigrationPlan: SchemaMigrationPlan {
        static var schemas: [any VersionedSchema.Type] {
            [MemorySchemaV1.self]
        }

        static var stages: [MigrationStage] {
            []
        }
    }

    // MARK: - Model Container Configuration

    extension PersistedMessage {
        /// Creates a model container configured for PersistedMessage.
        ///
        /// Uses ``MemorySchemaV1`` with ``MemoryMigrationPlan`` so existing
        /// v1 stores continue to open after future schema additions.
        static func makeContainer(inMemory: Bool = false) throws -> ModelContainer {
            let schema = Schema(versionedSchema: MemorySchemaV1.self)
            let configuration = ModelConfiguration(
                schema: schema,
                isStoredInMemoryOnly: inMemory
            )
            return try ModelContainer(
                for: schema,
                migrationPlan: MemoryMigrationPlan.self,
                configurations: [configuration]
            )
        }
    }
#endif
