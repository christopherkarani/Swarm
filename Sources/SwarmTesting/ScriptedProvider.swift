// ScriptedProvider.swift
// SwarmTesting
//
// A stand-in for a model, for tests of agents, tools and conversations.

import Swarm

/// A model stand-in that gives the replies you list and records what it was asked.
///
/// Use it to test an agent without a network or a model. Each request takes the
/// next reply, whether the agent streams or not:
///
/// ```swift
/// import Swarm
/// import SwarmTesting
/// import Testing
///
/// @Test func looksUpTheWeather() async throws {
///     let model = ScriptedProvider(
///         .toolCall("weather", ["city": "Nairobi"]),
///         .text("It is 24 degrees in Nairobi.")
///     )
///     let agent = try Agent("Answer weather questions.", inferenceProvider: model) {
///         WeatherTool()
///     }
///
///     let result = try await agent.run("How warm is Nairobi?")
///
///     #expect(result.output == "It is 24 degrees in Nairobi.")
///     #expect(result.toolCalls.map(\.toolName) == ["weather"])
///     #expect(await model.requests.count == 2)
/// }
/// ```
///
/// A request with no reply left throws ``ScriptedProviderError/noReplyLeft(request:)``,
/// so a test fails where an agent asks more often than you expected.
public actor ScriptedProvider: InferenceProvider {
    /// One reply of the script.
    public enum Reply: Sendable, ExpressibleByStringLiteral {
        /// A final answer.
        case text(String)
        /// A request to run one or more tools.
        case toolCalls([InferenceResponse.ParsedToolCall])
        /// A complete response, for token usage or a finish reason such as
        /// ``InferenceResponse/FinishReason/maxTokens``.
        case response(InferenceResponse)
        /// A request that fails, such as a lost connection.
        case failure(any Error)

        /// A request to run one tool.
        public static func toolCall(_ name: String, _ arguments: [String: SendableValue] = [:]) -> Reply {
            .toolCalls([InferenceResponse.ParsedToolCall(id: "call_\(name)", name: name, arguments: arguments)])
        }

        public init(stringLiteral value: String) {
            self = .text(value)
        }
    }

    /// What the agent sent for one reply.
    public struct Request: Sendable {
        /// The messages, in order. The first one is usually the system message.
        public let messages: [InferenceMessage]
        /// The tools the model could call.
        public let tools: [ToolSchema]
        /// The generation options.
        public let options: InferenceOptions

        /// The text of the system message, or an empty string.
        public var systemText: String {
            messages.first { $0.role == .system }?.content ?? ""
        }

        /// Every message as one text, for checks such as `contains`.
        public var text: String {
            messages.map(\.content).joined(separator: "\n")
        }
    }

    public nonisolated let capabilities: InferenceProviderCapabilities

    /// The requests received so far, oldest first.
    public private(set) var requests: [Request] = []

    private var replies: [Reply]

    /// Creates a provider that gives `replies` in order.
    public init(_ replies: Reply...) {
        self.init(replies: replies)
    }

    /// Creates a provider that gives `replies` in order.
    ///
    /// - Parameters:
    ///   - replies: The script.
    ///   - capabilities: What the provider claims to support. Add
    ///     ``InferenceProviderCapabilities/privateInference`` to stand in for
    ///     an on-device model.
    public init(
        replies: [Reply],
        capabilities: InferenceProviderCapabilities = [
            .conversationMessages, .nativeToolCalling, .streamingToolCalls, .emptyToolLists,
        ]
    ) {
        self.replies = replies
        self.capabilities = capabilities
    }

    // MARK: - InferenceProvider

    public func generate(prompt: String, options: InferenceOptions) async throws -> String {
        try await generate(messages: [.user(prompt)], options: options)
    }

    public nonisolated func stream(
        prompt: String,
        options: InferenceOptions
    ) -> AsyncThrowingStream<String, any Error> {
        stream(messages: [.user(prompt)], options: options)
    }

    public func generateWithToolCalls(
        prompt: String,
        tools: [ToolSchema],
        options: InferenceOptions
    ) async throws -> InferenceResponse {
        try await generateWithToolCalls(messages: [.user(prompt)], tools: tools, options: options)
    }

    public func generate(messages: [InferenceMessage], options: InferenceOptions) async throws -> String {
        try nextReply(to: Request(messages: messages, tools: [], options: options)).content ?? ""
    }

    public nonisolated func stream(
        messages: [InferenceMessage],
        options: InferenceOptions
    ) -> AsyncThrowingStream<String, any Error> {
        StreamHelper.makeTrackedStream(bufferingPolicy: .unbounded) { continuation in
            let text = try await self.generate(messages: messages, options: options)
            for word in Self.words(in: text) {
                continuation.yield(word)
            }
            continuation.finish()
        }
    }

    public func generateWithToolCalls(
        messages: [InferenceMessage],
        tools: [ToolSchema],
        options: InferenceOptions
    ) async throws -> InferenceResponse {
        try nextReply(to: Request(messages: messages, tools: tools, options: options))
    }

    public nonisolated func streamWithToolCalls(
        messages: [InferenceMessage],
        tools: [ToolSchema],
        options: InferenceOptions
    ) -> AsyncThrowingStream<InferenceStreamUpdate, any Error> {
        StreamHelper.makeTrackedStream(bufferingPolicy: .unbounded) { continuation in
            let response = try await self.generateWithToolCalls(messages: messages, tools: tools, options: options)
            for word in Self.words(in: response.content ?? "") {
                continuation.yield(.outputChunk(word))
            }
            if let usage = response.usage {
                continuation.yield(.usage(usage))
            }
            if !response.toolCalls.isEmpty {
                continuation.yield(.toolCallsCompleted(response.toolCalls))
            }
            if response.finishReason == .maxTokens || !response.transcriptMessages.isEmpty {
                continuation.yield(.finishedTurn(response))
            }
            continuation.finish()
        }
    }

    // MARK: - Script

    private func nextReply(to request: Request) throws -> InferenceResponse {
        requests.append(request)
        guard !replies.isEmpty else {
            throw ScriptedProviderError.noReplyLeft(request: requests.count)
        }
        switch replies.removeFirst() {
        case let .text(text):
            return InferenceResponse(content: text, finishReason: .completed)
        case let .toolCalls(calls):
            return InferenceResponse(toolCalls: calls, finishReason: .toolCall)
        case let .response(response):
            return response
        case let .failure(error):
            throw error
        }
    }

    /// Splits text the way a model streams it, keeping each space with the word before it.
    private static func words(in text: String) -> [String] {
        var words: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if character.isWhitespace {
                words.append(current)
                current = ""
            }
        }
        return current.isEmpty ? words : words + [current]
    }
}

/// An error from the script itself, not from the code under test.
public enum ScriptedProviderError: Error, Sendable, Equatable, CustomStringConvertible {
    /// The agent sent more requests than the script has replies.
    case noReplyLeft(request: Int)

    public var description: String {
        switch self {
        case let .noReplyLeft(request):
            "Request \(request) has no reply in the script. Add one to ScriptedProvider, or check why the agent asked again."
        }
    }
}
