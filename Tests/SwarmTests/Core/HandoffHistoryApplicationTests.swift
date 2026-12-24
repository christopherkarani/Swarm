// HandoffHistoryApplicationTests.swift
// SwarmTests
//
// Pure history projection: none / nested / summarized (newest part within a budget).

import Foundation
@testable import Swarm
import Testing

struct HandoffHistoryApplicationTests {
    private let conversation: [AgentTurnTranscript.Message] = [
        .system("You are a router."),
        .user("please route this"),
        .assistant(
            "handing off",
            toolCalls: [
                InferenceResponse.ParsedToolCall(
                    id: "call_handoff",
                    name: "handoff_to_target",
                    arguments: ["reason": .string("delegate")]
                ),
                InferenceResponse.ParsedToolCall(
                    id: "call_other",
                    name: "lookup",
                    arguments: [:]
                ),
            ]
        ),
        .toolResult(toolName: "handoff_to_target", result: "transfer", toolCallID: "call_handoff"),
        .toolResult(toolName: "lookup", result: "ok", toolCallID: "call_other"),
    ]

    @Test("None yields no messages and no summary metadata")
    func noneYieldsEmptyProjection() async {
        let projection = await HandoffHistoryApplication.apply(
            .none,
            conversation: conversation,
            skippingToolCallID: "call_handoff"
        )

        #expect(projection.messages.isEmpty, "`.none` must not carry source transcript")
        #expect(projection.metadata.isEmpty, "`.none` must not annotate summary metadata")
    }

    @Test("Nested skips the triggering tool-call and keeps the rest")
    func nestedSkipsTriggeringToolCall() async throws {
        let projection = await HandoffHistoryApplication.apply(
            .nested,
            conversation: conversation,
            skippingToolCallID: "call_handoff"
        )

        #expect(projection.messages.count == 3, "the source agent's instructions stay behind")
        #expect(projection.messages[0] == .user("please route this"))

        guard case let .assistant(content, toolCalls) = projection.messages[1] else {
            Issue.record("Expected a filtered assistant message")
            return
        }
        #expect(content == "handing off")
        #expect(toolCalls.count == 1)
        #expect(toolCalls[0].id == "call_other")
        #expect(toolCalls[0].name == "lookup")

        #expect(
            projection.messages[2] == .toolResult(toolName: "lookup", result: "ok", toolCallID: "call_other")
        )
        #expect(projection.metadata.isEmpty, "`.nested` must not add summary metadata")
    }

    @Test("Assistant that only contains the triggering tool-call is dropped")
    func assistantWithOnlyTriggeringToolCallIsDropped() async {
        let conversation: [AgentTurnTranscript.Message] = [
            .user("please route this"),
            .assistant(
                "",
                toolCalls: [
                    InferenceResponse.ParsedToolCall(
                        id: "call_handoff",
                        name: "handoff_to_target",
                        arguments: [:]
                    ),
                ]
            ),
            .toolResult(toolName: "handoff_to_target", result: "gone", toolCallID: "call_handoff"),
        ]

        let projection = await HandoffHistoryApplication.apply(
            .nested,
            conversation: conversation,
            skippingToolCallID: "call_handoff"
        )

        #expect(projection.messages == [.user("please route this")])
    }

    @Test("Summarized matches nested while it fits, and annotates mode plus maxTokens")
    func summarizedKeepsShortHistory() async {
        let nested = await HandoffHistoryApplication.apply(
            .nested,
            conversation: conversation,
            skippingToolCallID: "call_handoff"
        )
        let summarized = await HandoffHistoryApplication.apply(
            .summarized(maxTokens: 600),
            conversation: conversation,
            skippingToolCallID: "call_handoff"
        )

        #expect(summarized.messages == nested.messages)
        #expect(summarized.metadata["swarm.handoff.history.mode"] == .string("summarized"))
        #expect(summarized.metadata["swarm.handoff.history.maxTokens"] == .int(600))
    }

    @Test("Summarized keeps the newest turns within its budget")
    func summarizedDropsOlderTurns() async {
        let long = String(repeating: "word ", count: 400)
        let messages: [AgentTurnTranscript.Message] = [
            .system("You are a router."),
            .user("old question"),
            .assistant(long),
            .user("new question"),
            .assistant("new answer"),
        ]

        let projection = await HandoffHistoryApplication.apply(
            .summarized(maxTokens: 100),
            conversation: messages,
            skippingToolCallID: nil
        )
        #expect(projection.messages == [.user("new question"), .assistant("new answer")])

        let tooSmall = await HandoffHistoryApplication.apply(
            .summarized(maxTokens: 1),
            conversation: messages,
            skippingToolCallID: nil
        )
        #expect(tooSmall.messages.isEmpty)
    }

    @Test("Summarized on empty conversation still annotates metadata")
    func summarizedEmptyConversationAnnotatesMetadata() async {
        let projection = await HandoffHistoryApplication.apply(
            .summarized(maxTokens: 80),
            conversation: [],
            skippingToolCallID: nil
        )

        #expect(projection.messages.isEmpty)
        #expect(projection.metadata["swarm.handoff.history.mode"] == .string("summarized"))
        #expect(projection.metadata["swarm.handoff.history.maxTokens"] == .int(80))
    }
}
