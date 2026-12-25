// HandoffHistoryApplication.swift
// Swarm Framework
//
// Pure projection of source-agent conversation history into a handoff.

import Foundation

/// Applies a ``HandoffHistory`` strategy to a source conversation.
///
/// `.none` drops the transcript. `.nested` keeps it without the triggering
/// tool call and without the source agent's instructions, which are not meant
/// for the target. `.summarized` keeps the newest part that fits its budget and
/// annotates metadata with the mode / maxTokens keys. It doesn't call a model.
enum HandoffHistoryApplication: Sendable {
    /// Projected messages plus any history-strategy metadata.
    struct Projection: Sendable, Equatable {
        var messages: [AgentTurnTranscript.Message]
        var metadata: [String: SendableValue]
    }

    /// Projects `conversation` according to `history`.
    ///
    /// - Parameters:
    ///   - history: How prior turns are carried into the handoff.
    ///   - conversation: Source-agent transcript at the handoff site.
    ///   - skippingToolCallID: Tool-call id that triggered the handoff, omitted
    ///     from the nested assistant / tool-result projection.
    static func apply(
        _ history: HandoffHistory,
        conversation: [AgentTurnTranscript.Message],
        skippingToolCallID: String?
    ) async -> Projection {
        let messages: [AgentTurnTranscript.Message]
        switch history {
        case .none:
            messages = []
        case .nested:
            messages = nestedMessages(from: conversation, skippingToolCallID: skippingToolCallID)
        case .summarized(let maxTokens):
            messages = await newestMessages(
                in: nestedMessages(from: conversation, skippingToolCallID: skippingToolCallID),
                maxTokens: maxTokens
            )
        }

        return Projection(
            messages: messages,
            metadata: history.applyingSummaryMetadata(to: metadataSeed).metadata
        )
    }

    // MARK: Private

    private static let metadataSeed = HandoffInputData(
        sourceAgentName: "",
        targetAgentName: "",
        input: ""
    )

    /// Drops whole older turns, then shortens tool results, until the rest fits.
    private static func newestMessages(
        in messages: [AgentTurnTranscript.Message],
        maxTokens: Int
    ) async -> [AgentTurnTranscript.Message] {
        guard !messages.isEmpty else { return [] }
        let countTokens: @Sendable (String) async -> Int = { await PromptTokenBudgeting.countTokens(in: $0) }
        let fitted = await ContextWindow.fit(
            messages: messages.map(\.inferenceMessage),
            policy: ContextWindow.Policy(maxTokens: maxTokens, protectLeadingSystem: false, alwaysKeepLast: true),
            countTokens: countTokens
        )
        // The target gets the user's request as its input, so nothing is lost
        // when even the shortest history is too long.
        guard await countTokens(InferenceMessage.flattenPrompt(fitted)) <= maxTokens else { return [] }
        return fitted.map(AgentTurnTranscript.Message.init)
    }

    private static func nestedMessages(
        from conversation: [AgentTurnTranscript.Message],
        skippingToolCallID: String?
    ) -> [AgentTurnTranscript.Message] {
        let hasInstructions = if case .system = conversation.first { true } else { false }
        return conversation.dropFirst(hasInstructions ? 1 : 0).compactMap { message in
            switch message {
            case .system, .user:
                return message
            case let .assistant(content, toolCalls):
                let nestedToolCalls = toolCalls.filter { $0.id != skippingToolCallID }
                guard toolCalls.isEmpty || !nestedToolCalls.isEmpty else {
                    return nil
                }
                return .assistant(content, toolCalls: nestedToolCalls)
            case let .toolResult(_, _, toolCallID):
                guard toolCallID != skippingToolCallID else {
                    return nil
                }
                return message
            }
        }
    }
}
