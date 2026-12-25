// InferenceTypesTests.swift
// SwarmTests
//
// Comprehensive tests for InferenceOptions, InferenceResponse, ParsedToolCall, and FinishReason

import Foundation
@testable import Swarm
import Testing

// MARK: - InferenceOptionsTests

@Suite("InferenceOptions Tests")
struct InferenceOptionsTests {
    @Test("Default initialization")
    func defaultInitialization() {
        let options = InferenceOptions()

        #expect(options.temperature == 1.0)
        #expect(options.maxTokens == nil)
        #expect(options.stopSequences.isEmpty)
    }

    @Test("Custom initialization with all parameters")
    func customInitialization() {
        let options = InferenceOptions(
            temperature: 0.7,
            maxTokens: 1000,
            stopSequences: ["STOP", "END"]
        )

        #expect(options.temperature == 0.7)
        #expect(options.maxTokens == 1000)
        #expect(options.stopSequences == ["STOP", "END"])
    }
}

// MARK: - ParsedToolCallTests

@Suite("ParsedToolCall Tests")
struct ParsedToolCallTests {
    @Test("Basic initialization")
    func basicInitialization() {
        let toolCall = InferenceResponse.ParsedToolCall(
            name: "search",
            arguments: ["query": .string("Swift agents")]
        )

        #expect(toolCall.name == "search")
        #expect(toolCall.arguments["query"] == .string("Swift agents"))
    }
}

// MARK: - FinishReasonTests

@Suite("FinishReason Tests")
struct FinishReasonTests {
    @Test("Raw values are correct")
    func rawValuesCorrect() {
        #expect(InferenceResponse.FinishReason.completed.rawValue == "completed")
        #expect(InferenceResponse.FinishReason.toolCall.rawValue == "toolCall")
        #expect(InferenceResponse.FinishReason.maxTokens.rawValue == "maxTokens")
        #expect(InferenceResponse.FinishReason.contentFilter.rawValue == "contentFilter")
        #expect(InferenceResponse.FinishReason.cancelled.rawValue == "cancelled")
    }
}

// MARK: - InferenceResponseTests

@Suite("InferenceResponse Tests")
struct InferenceResponseTests {
    @Test("Default initialization")
    func defaultInitialization() {
        let response = InferenceResponse()

        #expect(response.content == nil)
        #expect(response.toolCalls.isEmpty)
        #expect(response.finishReason == .completed)
        #expect(response.hasToolCalls == false)
        #expect(response.transcriptMessages.isEmpty)
    }

    @Test("Initialization with tool calls only")
    func toolCallsOnlyInitialization() {
        let toolCall = InferenceResponse.ParsedToolCall(
            name: "search",
            arguments: ["query": .string("test")]
        )
        let response = InferenceResponse(toolCalls: [toolCall])

        #expect(response.content == nil)
        #expect(response.toolCalls.count == 1)
        #expect(response.toolCalls.first?.name == "search")
        #expect(response.finishReason == .completed)
        #expect(response.hasToolCalls == true)
    }
    @Test("Content with tool calls and custom finish reason")
    func fullInitialization() {
        let toolCall = InferenceResponse.ParsedToolCall(
            name: "search",
            arguments: ["query": .string("test")]
        )
        let response = InferenceResponse(
            content: "Here are the results:",
            toolCalls: [toolCall],
            finishReason: .toolCall
        )

        #expect(response.content == "Here are the results:")
        #expect(response.toolCalls.count == 1)
        #expect(response.finishReason == .toolCall)
        #expect(response.hasToolCalls == true)
    }

    @Test("InferenceOptions initialization with reasoning")
    func initializationWithReasoning() {
        let reasoning = ReasoningConfig(effort: .low, maxTokens: 4096, exclude: true)
        let options = InferenceOptions(reasoning: reasoning)

        #expect(options.reasoning?.effort == .low)
        #expect(options.reasoning?.maxTokens == 4096)
        #expect(options.reasoning?.exclude == true)
    }
}
