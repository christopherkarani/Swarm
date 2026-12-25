// SessionIntegrationTests.swift
// SwarmTests
//
// Integration tests for multi-turn conversation behavior with Session.
// Verifies that agents correctly store and retrieve session history.

import Foundation
@testable import Swarm
import Testing

// MARK: - SessionIntegrationTests

@Suite("Session Integration Tests", .ephemeralDefaultStores)
struct SessionIntegrationTests {

    // MARK: - Basic Multi-Turn Conversation Tests

    @Test("Multi-turn conversation stores messages")
    func multiTurnConversationStoresMessages() async throws {
        let session = InMemorySession()
        let mockProvider = MockInferenceProvider(responses: [
            "Hello! How can I help you?",
            "I'm doing great, thank you for asking!"
        ])

        let agent = try Agent(
            tools: [],
            instructions: "You are a helpful assistant.",
            inferenceProvider: mockProvider
        )

        let result1 = try await agent.run("Hello!", session: session)
        #expect(result1.output == "Hello! How can I help you?")

        let result2 = try await agent.run("How are you?", session: session)
        #expect(result2.output == "I'm doing great, thank you for asking!")

        // Verify session contains all messages (user + assistant for each turn)
        let items = try await session.getAllItems()
        #expect(items.count == 4)

        #expect(items[0].role == .user)
        #expect(items[0].content == "Hello!")
        #expect(items[1].role == .assistant)
        #expect(items[1].content == "Hello! How can I help you?")
        #expect(items[2].role == .user)
        #expect(items[2].content == "How are you?")
        #expect(items[3].role == .assistant)
        #expect(items[3].content == "I'm doing great, thank you for asking!")
    }

    // MARK: - Multiple Agents Sharing Session Tests

    @Test("Multiple agents can share the same session")
    func multipleAgentsSharingSession() async throws {
        let sharedSession = InMemorySession()

        let mockProvider1 = MockInferenceProvider(responses: [
            "I understand you want to calculate something."
        ])
        let agent1 = try Agent(
            tools: [],
            instructions: "You are a math assistant.",
            inferenceProvider: mockProvider1
        )

        let mockProvider2 = MockInferenceProvider(responses: [
            "Based on the previous context, I can help with that calculation."
        ])
        let agent2 = try Agent(
            tools: [],
            instructions: "You are a helpful assistant.",
            inferenceProvider: mockProvider2
        )

        _ = try await agent1.run("I need to calculate 2+2", session: sharedSession)

        _ = try await agent2.run("Please continue", session: sharedSession)

        // Verify session contains messages from both interactions
        let items = try await sharedSession.getAllItems()
        #expect(items.count == 4)

        // Verify agent 2 received the history from agent 1
        let agent2Calls = await mockProvider2.generateMessageCalls
        #expect(agent2Calls.count == 1)
        let agent2Messages = agent2Calls[0].messages
        #expect(agent2Messages.contains { $0.content.contains("calculate") })
    }

    @Test("Agent works without session parameter (backward compatibility)")
    func agentWorksWithoutSession() async throws {
        let mockProvider = MockInferenceProvider(responses: [
            "Hello, world!"
        ])

        let agent = try Agent(
            tools: [],
            instructions: "You are a helpful assistant.",
            inferenceProvider: mockProvider
        )

        let result = try await agent.run("Hello")

        #expect(result.output == "Hello, world!")
        #expect(result.iterationCount == 1)
    }

    // MARK: - Session Isolation Tests

    @Test("Different sessions do not interfere with each other")
    func sessionIsolation() async throws {
        let session1 = InMemorySession(sessionId: "session-1")
        let session2 = InMemorySession(sessionId: "session-2")

        let mockProvider = MockInferenceProvider(responses: [
            "Response for session 1",
            "Response for session 2",
            "Second response for session 1"
        ])

        let agent = try Agent(
            tools: [],
            instructions: "You are a helpful assistant.",
            inferenceProvider: mockProvider
        )

        _ = try await agent.run("Message for session 1", session: session1)

        _ = try await agent.run("Message for session 2", session: session2)

        _ = try await agent.run("Another message for session 1", session: session1)

        // Verify session 1 has its own messages (4 messages: 2 turns x 2)
        let session1Items = try await session1.getAllItems()
        #expect(session1Items.count == 4)
        #expect(session1Items[0].content == "Message for session 1")
        #expect(session1Items[2].content == "Another message for session 1")

        // Verify session 2 has its own messages (2 messages: 1 turn x 2)
        let session2Items = try await session2.getAllItems()
        #expect(session2Items.count == 2)
        #expect(session2Items[0].content == "Message for session 2")
    }

    // MARK: - Tool Calls with Session Tests

    @Test("Session stores messages during tool-using conversations")
    func sessionWithToolCalls() async throws {
        let session = InMemorySession()
        let mockTool = MockTool(
            name: "calculator",
            description: "Performs calculations",
            result: .string("4")
        )

        let mockProvider = MockInferenceProvider()
        // Use native tool calling: first response triggers the tool, second returns text
        await mockProvider.setToolCallResponses([
            InferenceResponse(
                content: nil,
                toolCalls: [
                    InferenceResponse.ParsedToolCall(
                        id: "call_calc",
                        name: "calculator",
                        arguments: ["expression": .string("2+2")]
                    )
                ],
                finishReason: .toolCall,
                usage: nil
            ),
            InferenceResponse(
                content: "The result is 4",
                toolCalls: [],
                finishReason: .completed,
                usage: nil
            )
        ])

        let agent = try Agent(
            tools: [mockTool],
            instructions: "You are a math assistant.",
            inferenceProvider: mockProvider
        )

        let result = try await agent.run("What is 2+2?", session: session)

        #expect(result.output == "The result is 4")

        // Verify session stores the replayable transcript shape
        let items = try await session.getAllItems()
        #expect(items.count == 4)
        #expect(items[0].role == .user)
        #expect(items[0].content == "What is 2+2?")
        #expect(items[1].role == .assistant)
        #expect(items[2].role == .tool)
        #expect(items[2].content == "4")
        #expect(items[3].role == .assistant)
        #expect(items[3].content == "The result is 4")

        let transcript = SwarmTranscript(memoryMessages: items)
        try transcript.validateReplayCompatibility()
        #expect(transcript.entries.count == 4)
        #expect(transcript.entries[1].toolCalls.count == 1)
        #expect(transcript.entries[1].toolCalls.first?.id == "call_calc")
        #expect(transcript.entries[1].toolCalls.first?.name == "calculator")
        #expect(transcript.entries[2].toolCallID == "call_calc")
        #expect(transcript.entries[2].toolName == "calculator")
    }

    // MARK: - Edge Cases

    @Test("Session handles rapid sequential runs")
    func sessionHandlesRapidRuns() async throws {
        let session = InMemorySession()
        var responses: [String] = []
        for i in 1...10 {
            responses.append("Response \(i)")
        }
        let mockProvider = MockInferenceProvider(responses: responses)

        let agent = try Agent(
            tools: [],
            instructions: "You are a helpful assistant.",
            inferenceProvider: mockProvider
        )

        for i in 1...10 {
            _ = try await agent.run("Message \(i)", session: session)
        }

        let items = try await session.getAllItems()
        #expect(items.count == 20) // 10 user + 10 assistant messages

        #expect(items[0].content == "Message 1")
        #expect(items[1].content == "Response 1")
        #expect(items[18].content == "Message 10")
        #expect(items[19].content == "Response 10")
    }

}
