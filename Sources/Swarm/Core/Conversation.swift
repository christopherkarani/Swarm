import Foundation

/// Stateful multi-turn conversation wrapper for agent interaction.
///
/// `Conversation` maintains message history across multiple turns,
/// enabling stateful chat-like interactions with an agent. Each message
/// sent by the user and each response from the assistant is stored,
/// creating a complete transcript of the dialogue.
///
/// ## Usage
///
/// Create a conversation with an agent:
///
/// ```swift
/// let conversation = Conversation(with: agent)
///
/// // First turn
/// let response1 = try await conversation.send("What is Swift?")
/// print(response1.output)
///
/// // Second turn (includes history from first)
/// let response2 = try await conversation.send("How does concurrency work?")
/// // The agent can reference "Swift" from the first message
/// ```
///
/// ## Conversation State
///
/// The conversation stores:
/// - All user messages
/// - All assistant responses
/// - Tool call history (via the underlying runtime)
///
/// This history is automatically included in subsequent calls to ``send(_:)``,
/// ``stream(_:)``, and ``streamText(_:)``.
///
/// A conversation always has its own ``Session``. When you don't pass one, it
/// creates an ``InMemorySession``, so several conversations can share one agent
/// without seeing each other's messages.
///
/// Turns run one at a time. A message sent while another turn is running waits
/// for that turn, in the order the calls arrive.
///
/// ## Relationship to Other Types
///
/// - ``AgentRuntime``: The underlying runtime that processes each turn
/// - ``Session``: Storage for conversation history, in memory unless you pass one
/// - ``AgentObserver``: Optional callback receiver for lifecycle events
public actor Conversation {
    /// A single message in a conversation transcript.
    ///
    /// `Message` represents one turn in the conversation, either from
    /// the user or the assistant. Messages are immutable and can be
    /// safely shared across concurrency domains.
    public struct Message: Sendable, Equatable {
        /// The role of a participant in a conversation.
        public enum Role: String, Sendable {
            /// The end user sending messages to the agent.
            case user
            
            /// The AI assistant generating responses.
            case assistant
        }

        /// The role of the message sender.
        public let role: Role
        
        /// The text content of the message.
        public let text: String

        /// Creates a new message with the specified role and text.
        ///
        /// - Parameters:
        ///   - role: The role of the message sender (``user`` or ``assistant``)
        ///   - text: The text content of the message
        public init(role: Role, text: String) {
            self.role = role
            self.text = text
        }
    }

    /// The conversation history as an array of messages.
    ///
    /// This property provides read-only access to all messages in the
    /// conversation, in chronological order. The array includes both
    /// user messages and assistant responses.
    public var messages: [Message] {
        _messages
    }

    /// An optional observer for agent lifecycle events.
    ///
    /// Set this property to receive callbacks during agent execution,
    /// such as when the agent starts processing, completes a turn,
    /// or encounters an error.
    public var observer: (any AgentObserver)?

    private let agent: any AgentRuntime
    private let session: any Session
    private var _messages: [Message] = []
    private var isTurnRunning = false
    private var waitingTurns: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)] = []

    /// Creates a new conversation with the specified agent.
    ///
    /// Use this initializer to create a conversation that wraps an agent
    /// runtime. The conversation keeps its history in a session, which the
    /// agent reads on every turn.
    ///
    /// - Parameters:
    ///   - agent: The agent runtime to use for processing messages
    ///   - session: The session that stores the conversation. Pass a persistent
    ///     one, such as ``FileSession``, to continue after the app restarts.
    ///     When `nil`, the conversation uses a new ``InMemorySession``.
    ///   - observer: An optional observer to receive lifecycle callbacks
    ///     during agent execution
    public init(with agent: some AgentRuntime, session: (any Session)? = nil, observer: (any AgentObserver)? = nil) {
        self.init(agent: agent, session: session, observer: observer, messages: [])
    }

    init(
        agent: any AgentRuntime,
        session: (any Session)?,
        observer: (any AgentObserver)?,
        messages: [Message]
    ) {
        self.agent = agent
        self.session = session ?? InMemorySession()
        self.observer = observer
        _messages = messages
    }

    /// Sends a user message and returns the complete agent response.
    ///
    /// This method appends the user message to the conversation history,
    /// runs the agent with the current context (including all previous
    /// messages), and appends the assistant's response to the history.
    ///
    /// - Parameter input: The user's message text to send
    /// - Returns: The complete result from the agent, including output
    ///   text and any tool calls or metadata
    /// - Throws: An error if the agent fails to process the message
    @discardableResult
    public func send(_ input: String) async throws -> AgentResult {
        try await waitForTurn()
        defer { finishTurn() }

        _messages.append(.init(role: .user, text: input))
        let result = try await agent.run(input, session: session, observer: observer)
        _messages.append(.init(role: .assistant, text: result.output))
        return result
    }

    /// Streams agent events for a user message.
    ///
    /// This method provides true streaming of agent events, allowing you
    /// to receive and process events as they occur during agent execution.
    /// ``messages`` gets the user message when the turn starts, and the
    /// assistant's reply just before the `.lifecycle(.completed)` event.
    ///
    /// - Parameter input: The user's message text to send
    /// - Returns: An async stream of agent events (tokens, chunks, lifecycle events)
    ///
    /// ## Example
    ///
    /// ```swift
    /// let conversation = Conversation(with: agent)
    ///
    /// for try await event in conversation.stream("Tell me a story") {
    ///     switch event {
    ///     case .output(.token(let token)):
    ///         print(token, terminator: "")
    ///     case .lifecycle(.completed(let result)):
    ///         print("\nCompleted with: \(result.output)")
    ///     case .lifecycle(.failed(let error)):
    ///         print("Error: \(error)")
    ///     default:
    ///         break
    ///     }
    /// }
    /// ```
    ///
    /// The turn stops when you stop reading the stream. A turn that fails or
    /// is stopped adds no assistant message.
    public nonisolated func stream(_ input: String) -> AsyncThrowingStream<AgentEvent, Error> {
        StreamHelper.makeTrackedStream(bufferingPolicy: .unbounded) { (continuation: AsyncThrowingStream<AgentEvent, Error>.Continuation) in
            _ = try await self.runStreamedTurn(input) { event in
                continuation.yield(event)
            }
            continuation.finish()
        }
    }

    /// Streams the text response for a user message.
    ///
    /// This method streams the agent's response and collects the text output,
    /// appending both the user message and the complete assistant response
    /// to the conversation history. It's a convenience method that combines
    /// streaming with automatic history management.
    ///
    /// - Parameter input: The user's message text to send
    /// - Returns: The complete text response from the agent
    /// - Throws: An error if streaming fails
    /// 4. Returns that output, the same text ``send(_:)`` would return
    @discardableResult
    public func streamText(_ input: String) async throws -> String {
        try await runStreamedTurn(input) { _ in }
    }

    /// Runs one streamed turn and returns the final output.
    private func runStreamedTurn(
        _ input: String,
        onEvent: @Sendable (AgentEvent) -> Void
    ) async throws -> String {
        try await waitForTurn()
        defer { finishTurn() }

        _messages.append(.init(role: .user, text: input))

        // Tokens can include text from before a tool call or a retried request,
        // so they only stand in for the output of a runtime that never sends
        // `.completed`.
        var streamedText = ""
        var output: String?
        for try await event in agent.stream(input, session: session, observer: observer) {
            switch event {
            case .output(.token(let text)), .output(.chunk(let text)):
                streamedText += text
            case .lifecycle(.completed(let result)):
                output = result.output
                _messages.append(.init(role: .assistant, text: result.output))
            default:
                break
            }
            onEvent(event)
        }

        if let output {
            return output
        }
        try Task.checkCancellation()
        _messages.append(.init(role: .assistant, text: streamedText))
        return streamedText
    }

    // MARK: - Turn order

    /// Waits until no other turn is running, then claims the turn.
    private func waitForTurn() async throws {
        try Task.checkCancellation()
        guard isTurnRunning else {
            isTurnRunning = true
            return
        }

        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waitingTurns.append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.stopWaiting(id) }
        }
    }

    /// Hands the turn to the next waiting call, if there is one.
    private func finishTurn() {
        if waitingTurns.isEmpty {
            isTurnRunning = false
        } else {
            waitingTurns.removeFirst().continuation.resume()
        }
    }

    private func stopWaiting(_ id: UUID) {
        guard let index = waitingTurns.firstIndex(where: { $0.id == id }) else { return }
        waitingTurns.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    /// Creates an isolated branch of the current conversation state.
    ///
    /// Branching creates a new ``Conversation`` that starts with the same
    /// transcript and observer as the current conversation. This is useful
    /// when you want to explore different paths from a common starting point
    /// without affecting the original conversation.
    ///
    /// When the wrapped runtime supports native branching
    /// (``ConversationBranchingRuntime``), its execution state is forked
    /// as well. Otherwise, Swarm branches by cloning the conversation session.
    ///
    /// - Returns: A new ``Conversation`` with the same initial state
    /// - Throws: An error if branching fails
    public func branch() async throws -> Conversation {
        let branchedAgent: any AgentRuntime
        if let branchingRuntime = agent as? any ConversationBranchingRuntime {
            branchedAgent = try await branchingRuntime.branchConversationRuntime()
        } else {
            branchedAgent = agent
        }

        let branchedSession = try await Self.branchSession(session)
        return Conversation(
            agent: branchedAgent,
            session: branchedSession,
            observer: observer,
            messages: _messages
        )
    }

    private static func branchSession(_ session: any Session) async throws -> any Session {
        if let branchingSession = session as? any ConversationBranchingSession {
            return try await branchingSession.branchConversationSession()
        }

        let branched = InMemorySession()
        let items = try await session.getAllItems()
        try await branched.addItems(items)
        return branched
    }
}
