// AgentTurnTranscript.swift
// Swarm Framework

import Foundation

/// Value-level owner for an agent turn's inference and persistence projections.
/// Effects remain in the surrounding Agent tool-loop shell.
struct AgentTurnTranscript: Sendable, Equatable {
    enum Message: Sendable, Equatable {
        case system(String)
        case user(String)
        case assistant(String, toolCalls: [InferenceResponse.ParsedToolCall] = [])
        case toolResult(toolName: String, result: String, toolCallID: String? = nil)

        var formatted: String {
            ConversationHistoryRenderer.lines(for: inferenceMessage, style: .bracketed)
                .joined(separator: "\n")
        }

        var inferenceMessage: InferenceMessage {
            switch self {
            case let .system(content): return .system(content)
            case let .user(content): return .user(content)
            case let .assistant(content, toolCalls):
                return .assistant(content, toolCalls: toolCalls.map {
                    InferenceMessage.ToolCall(
                        id: $0.id,
                        name: $0.name,
                        arguments: $0.arguments,
                        thoughtSignature: $0.thoughtSignature
                    )
                })
            case let .toolResult(toolName, result, toolCallID):
                return .tool(name: toolName, content: result, toolCallID: toolCallID)
            }
        }

        init(_ message: InferenceMessage) {
            switch message.body {
            case let .system(content):
                self = .system(content)
            case let .user(content):
                self = .user(content)
            case let .assistant(content, toolCalls):
                self = .assistant(
                    content,
                    toolCalls: toolCalls.map {
                        InferenceResponse.ParsedToolCall(
                            id: $0.id,
                            name: $0.name,
                            arguments: $0.arguments,
                            thoughtSignature: $0.thoughtSignature
                        )
                    }
                )
            case let .tool(name, content, toolCallID):
                self = .toolResult(
                    toolName: name,
                    result: content,
                    toolCallID: toolCallID
                )
            }
        }
    }

    struct FinalizedResponse: Sendable, Equatable {
        let content: String
        let structuredOutput: StructuredOutputResult?

        init(content: String, structuredOutput: StructuredOutputResult? = nil) {
            self.content = content
            self.structuredOutput = structuredOutput
        }
    }

    private(set) var conversationMessages: [Message]
    private(set) var memoryMessages: [MemoryMessage]
    /// What the model sees in place of a long tool result, by index into
    /// `conversationMessages`. Everything that outlives the turn keeps the full
    /// text, because the pointer in the short one can't be resolved later.
    private var shortenedResults: [Int: String] = [:]
    /// Audio and images that belong to the user's input. They go to the model
    /// for this turn only and are not stored.
    private let inputAttachments: [InferenceMessage.Attachment]
    private let inputIndex: Int

    var inferenceMessages: [InferenceMessage] {
        var messages = conversationMessages.map(\.inferenceMessage)
        for (index, text) in shortenedResults {
            guard case let .toolResult(toolName, _, toolCallID) = conversationMessages[index] else { continue }
            messages[index] = .tool(name: toolName, content: text, toolCallID: toolCallID)
        }
        if !inputAttachments.isEmpty, messages.indices.contains(inputIndex) {
            messages[inputIndex] = InferenceMessage(
                body: messages[inputIndex].body,
                attachments: inputAttachments
            )
        }
        return messages
    }

    /// - Parameter inputAttachments: Sent with the last of `conversationMessages`,
    ///   which has to be the user's input then.
    init(
        conversationMessages: [Message] = [],
        memoryMessages: [MemoryMessage] = [],
        inputAttachments: [InferenceMessage.Attachment] = []
    ) {
        self.conversationMessages = conversationMessages
        self.memoryMessages = memoryMessages
        self.inputAttachments = inputAttachments
        inputIndex = conversationMessages.count - 1
    }

    mutating func appendAssistant(
        content: String,
        toolCalls: [InferenceResponse.ParsedToolCall] = [],
        structuredOutput: StructuredOutputResult? = nil
    ) {
        conversationMessages.append(.assistant(content, toolCalls: toolCalls))
        memoryMessages.append(
            SwarmTranscriptCodec.encodeMessage(
                role: .assistant,
                content: content,
                toolCalls: toolCalls,
                structuredOutput: structuredOutput
            )
        )
    }

    /// - Parameter shortened: Sent to the model during this turn instead of `result`.
    mutating func appendToolResult(
        toolName: String,
        result: String,
        shortened: String? = nil,
        toolCallID: String? = nil
    ) {
        shortenedResults[conversationMessages.count] = shortened
        conversationMessages.append(.toolResult(toolName: toolName, result: result, toolCallID: toolCallID))
        memoryMessages.append(
            SwarmTranscriptCodec.encodeMessage(
                role: .tool,
                content: result,
                toolName: toolName,
                toolCallID: toolCallID
            )
        )
    }

    /// Sends full tool results from now on.
    mutating func restoreFullToolResults() {
        shortenedResults = [:]
    }

    mutating func appendOwnedLoopTranscript(
        _ messages: [InferenceMessage],
        finalizedResponse: FinalizedResponse
    ) {
        guard !messages.isEmpty else {
            appendAssistant(
                content: finalizedResponse.content,
                structuredOutput: finalizedResponse.structuredOutput
            )
            return
        }

        var ownedConversation = messages.map(Message.init)
        var ownedMemory = messages.map(SwarmTranscriptCodec.encode)
        if let structuredOutput = finalizedResponse.structuredOutput,
           let last = ownedConversation.indices.last
        {
            let toolCalls: [InferenceResponse.ParsedToolCall]
            if case let .assistant(_, calls) = ownedConversation[last] {
                toolCalls = calls
                ownedConversation[last] = .assistant(finalizedResponse.content, toolCalls: calls)
            } else {
                toolCalls = []
            }

            if ownedMemory[last].role == .assistant {
                let previous = ownedMemory[last]
                ownedMemory[last] = SwarmTranscriptCodec.encodeMessage(
                    role: .assistant,
                    content: finalizedResponse.content,
                    timestamp: previous.timestamp,
                    messageID: previous.id,
                    metadata: previous.metadata,
                    toolCalls: toolCalls,
                    structuredOutput: structuredOutput
                )
            }
        }

        conversationMessages.append(contentsOf: ownedConversation)
        memoryMessages.append(contentsOf: ownedMemory)
    }
}
