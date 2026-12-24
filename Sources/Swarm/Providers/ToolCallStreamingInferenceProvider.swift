// ToolCallStreamingInferenceProvider.swift
// Swarm Framework
//
// Streaming tool-call updates on the InferenceProvider seam.

import Foundation

/// Provider-originated streaming updates used for live tool-call experiences.
public enum InferenceStreamUpdate: Sendable, Equatable {
    /// A chunk of assistant text produced during streaming.
    case outputChunk(String)

    /// A partial tool call update (arguments JSON fragment).
    case toolCallPartial(PartialToolCallUpdate)

    /// Completed tool calls ready for execution.
    ///
    /// The agent stops reading here to run the tools, so send ``usage(_:)`` first.
    case toolCallsCompleted([InferenceResponse.ParsedToolCall])

    /// Token usage of the turn. Send it before ``toolCallsCompleted(_:)``.
    case usage(TokenUsage)

    /// The whole finished turn, sent last when the other updates can't express it.
    ///
    /// Sent for a provider-owned turn, with its inner transcript, and for a reply
    /// that reached the output token limit, with
    /// ``InferenceResponse/FinishReason/maxTokens``.
    case finishedTurn(InferenceResponse)
}
