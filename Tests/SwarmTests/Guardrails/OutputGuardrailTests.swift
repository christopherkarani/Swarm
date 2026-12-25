// OutputGuardrailTests.swift
// SwarmTests

import Foundation
@testable import Swarm
import Testing

// MARK: - MockAgent

/// A minimal mock agent for testing guardrails.
struct MockAgent: AgentRuntime {
    nonisolated let tools: [any AnyJSONTool]
    nonisolated let instructions: String
    nonisolated let configuration: AgentConfiguration
    nonisolated let memory: (any Memory)?
    nonisolated let inferenceProvider: (any InferenceProvider)?
    nonisolated let tracer: (any Tracer)?

    let mockResult: AgentResult

    init(
        tools: [any AnyJSONTool] = [],
        instructions: String = "Mock agent instructions",
        configuration: AgentConfiguration = .default,
        memory: (any Memory)? = nil,
        inferenceProvider: (any InferenceProvider)? = nil,
        tracer: (any Tracer)? = nil,
        mockResult: AgentResult = AgentResult(
            output: "Mock agent output",
            toolCalls: [],
            toolResults: [],
            iterationCount: 1
        )
    ) {
        self.tools = tools
        self.instructions = instructions
        self.configuration = configuration
        self.memory = memory
        self.inferenceProvider = inferenceProvider
        self.tracer = tracer
        self.mockResult = mockResult
    }

    func run(_: String, session _: (any Session)? = nil, observer _: (any AgentObserver)? = nil) async throws -> AgentResult {
        mockResult
    }

    nonisolated func stream(_ input: String, session _: (any Session)? = nil, observer _: (any AgentObserver)? = nil) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.lifecycle(.started(input: input)))
            continuation.finish()
        }
    }

    func cancel() async {}
}

// MARK: - OutputGuardrailTests

@Suite("OutputGuardrail Protocol Tests")
struct OutputGuardrailTests {
    // MARK: - OutputGuard Basic Tests

    @Test("OutputGuard stores name correctly")
    func closureGuardrailName() {
        // Given
        let name = "content_filter"
        let guardrail = OutputGuard(name) { _, _, _ in .passed() }

        // Then
        #expect(guardrail.name == name)
    }

    @Test("OutputGuardexecutes handler on validate")
    func closureGuardrailExecutesHandler() async throws {
        // Given
        actor CallCapture {
            var called = false
            func set() { called = true }
            func get() -> Bool { called }
        }
        let capture = CallCapture()
        let guardrail = OutputGuard("test") { _, _, _ in
            await capture.set()
            return .passed()
        }
        let agent = MockAgent()

        // When
        _ = try await guardrail.validate("output", agent: agent, context: nil)

        // Then
        let wasCalled = await capture.get()
        #expect(wasCalled == true)
    }

    // MARK: - Passed Result Tests

    @Test("OutputGuardreturns passed result")
    func closureGuardrailPassedResult() async throws {
        // Given
        let guardrail = OutputGuard("allow_all") { _, _, _ in
            .passed(message: "Content is safe")
        }
        let agent = MockAgent()

        // When
        let result = try await guardrail.validate("Safe output", agent: agent, context: nil)

        // Then
        #expect(result.tripwireTriggered == false)
        #expect(result.message == "Content is safe")
    }

    @Test("OutputGuardpasses output to handler")
    func closureGuardrailReceivesOutput() async throws {
        // Given
        let expectedOutput = "This is the output to validate"
        let guardrail = OutputGuard("validator") { output, _, _ in
            #expect(output == expectedOutput)
            return .passed()
        }
        let agent = MockAgent()

        // When
        _ = try await guardrail.validate(expectedOutput, agent: agent, context: nil)
    }

    // MARK: - Tripwire Result Tests

    @Test("OutputGuardreturns tripwire result")
    func closureGuardrailTripwireResult() async throws {
        // Given
        let guardrail = OutputGuard("block_profanity") { output, _, _ in
            if output.contains("badword") {
                return .tripwire(
                    message: "Profanity detected",
                    outputInfo: .dictionary(["word": .string("badword")])
                )
            }
            return .passed()
        }
        let agent = MockAgent()

        // When
        let result = try await guardrail.validate("This contains badword", agent: agent, context: nil)

        // Then
        #expect(result.tripwireTriggered == true)
        #expect(result.message == "Profanity detected")
        #expect(result.outputInfo != nil)
    }

    // MARK: - Agent Parameter Tests

    @Test("OutputGuardreceives agent parameter")
    func closureGuardrailWithAgent() async throws {
        // Given
        let expectedInstructions = "Test agent instructions"
        let agent = MockAgent(instructions: expectedInstructions)

        let guardrail = OutputGuard("agent_checker") { _, receivedAgent, _ in
            #expect(receivedAgent.instructions == expectedInstructions)
            return .passed()
        }

        // When
        _ = try await guardrail.validate("output", agent: agent, context: nil)
    }

    // MARK: - Context Parameter Tests

    @Test("OutputGuardreceives context when provided")
    func closureGuardrailWithContext() async throws {
        // Given
        let context = AgentContext(input: "Original query")
        await context.set("custom_key", value: .string("custom_value"))

        let guardrail = OutputGuard("context_reader") { _, _, receivedContext in
            #expect(receivedContext != nil)
            return .passed()
        }
        let agent = MockAgent()

        // When
        _ = try await guardrail.validate("output", agent: agent, context: context)
    }

    // MARK: - Error Handling Tests

    @Test("OutputGuardpropagates thrown errors")
    func closureGuardrailThrowsError() async {
        // Given
        struct TestError: Error, Equatable {}
        let guardrail = OutputGuard("error_thrower") { _, _, _ in
            throw TestError()
        }
        let agent = MockAgent()

        // When/Then
        do {
            _ = try await guardrail.validate("output", agent: agent, context: nil as AgentContext?)
            Issue.record("Expected TestError to be thrown")
        } catch is TestError {
            // Success - error was propagated
        } catch {
            Issue.record("Expected TestError but got: \(error)")
        }
    }
}
