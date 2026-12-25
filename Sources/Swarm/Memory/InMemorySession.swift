// InMemorySession.swift
// Swarm Framework
//
// In-memory implementation of the Session protocol.

import Foundation

// MARK: - InMemorySession

/// In-memory session implementation for testing and simple use cases.
///
/// `InMemorySession` stores conversation history in memory, providing
/// fast access for single-process applications. Data is lost when the
/// session is deallocated.
///
/// This implementation is ideal for:
/// - Unit testing and development
/// - Short-lived conversations
/// - Applications that don't require persistence
///
/// ## Example Usage
/// ```swift
/// // Create with auto-generated session ID
/// let session = InMemorySession()
///
/// // Or with a custom session ID
/// let customSession = InMemorySession(sessionId: "user-123-chat")
///
/// // Add conversation messages
/// try await session.addItem(.user("What's the weather?"))
/// try await session.addItem(.assistant("It's sunny today!"))
///
/// // Retrieve recent history
/// let recent = try await session.getItems(limit: 10)
/// ```
public actor InMemorySession: Session {
    // MARK: Public

    /// Unique identifier for this session.
    nonisolated public let sessionId: String

    // MARK: - Session Protocol Properties

    /// Number of items currently stored in the session.
    public var itemCount: Int {
        items.count
    }

    /// Whether the session contains no items.
    public var isEmpty: Bool {
        items.isEmpty
    }

    // MARK: - Initialization

    /// Creates a new in-memory session.
    ///
    /// - Parameter sessionId: Unique identifier for the session.
    ///   Defaults to a new UUID string if not provided.
    public init(sessionId: String = UUID().uuidString) {
        self.sessionId = sessionId
    }

    public func getItemCount() async throws -> Int {
        items.count
    }

    // MARK: - Session Protocol Methods

    public func getItems(limit: Int?) async throws -> [MemoryMessage] {
        guard let limit else {
            return items
        }

        guard limit > 0 else {
            return []
        }

        // Return last N items in chronological order
        let startIndex = max(0, items.count - limit)
        return Array(items[startIndex...])
    }

    public func addItems(_ newItems: [MemoryMessage]) async throws {
        items.append(contentsOf: newItems)
    }

    public func popItem() async throws -> MemoryMessage? {
        guard !items.isEmpty else {
            return nil
        }
        return items.removeLast()
    }

    public func clearSession() async throws {
        items.removeAll()
    }

    // MARK: Private

    private var items: [MemoryMessage] = []
}

extension InMemorySession: ConversationBranchingSession {
    package func branchConversationSession() async throws -> any Session {
        let branched = InMemorySession()
        try await branched.addItems(items)
        return branched
    }
}
