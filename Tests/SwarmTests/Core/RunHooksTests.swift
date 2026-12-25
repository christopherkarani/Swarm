// AgentObserverTests.swift
// SwarmTests
//
// Comprehensive tests for AgentObserver lifecycle system.

import Foundation
@testable import Swarm
import Testing

// MARK: - MockAgentForAgentObserver

/// Mock agent for testing observer.
private struct MockAgentForAgentObserver: AgentRuntime {
    let tools: [any AnyJSONTool] = []
    let instructions: String = "Mock agent"
    let configuration: AgentConfiguration

    init(name: String = "mock_agent") {
        configuration = AgentConfiguration(name: name)
    }

    func run(_ input: String, session _: (any Session)? = nil, observer _: (any AgentObserver)? = nil) async throws -> AgentResult {
        AgentResult(output: "Mock response: \(input)")
    }

    nonisolated func stream(_ input: String, session _: (any Session)? = nil, observer _: (any AgentObserver)? = nil) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.lifecycle(.started(input: input)))
            continuation.yield(.lifecycle(.completed(result: AgentResult(output: "Mock response"))))
            continuation.finish()
        }
    }

    func cancel() async {}
}

// MARK: - RecordingObserver

/// Recording hook for testing - captures all events in order.
private actor RecordingObserver: AgentObserver {
    var events: [String] = []

    func onAgentStart(context _: AgentContext?, agent _: any AgentRuntime, input: String) async {
        events.append("agentStart:\(input)")
    }

    func onAgentEnd(context _: AgentContext?, agent _: any AgentRuntime, result: AgentResult) async {
        events.append("agentEnd:\(result.output)")
    }

    func onError(context _: AgentContext?, agent _: any AgentRuntime, error: Error) async {
        events.append("error:\(error.localizedDescription)")
    }

    func onHandoff(context _: AgentContext?, fromAgent _: any AgentRuntime, toAgent _: any AgentRuntime) async {
        events.append("handoff")
    }

    func onToolStart(context _: AgentContext?, agent _: any AgentRuntime, call: ToolCall) async {
        events.append("toolStart:\(call.toolName)")
    }

    func onToolEnd(context _: AgentContext?, agent _: any AgentRuntime, result: ToolResult) async {
        events.append("toolEnd:unknown") // Updating to match lack of tool name in hook
    }

    func onLLMStart(context _: AgentContext?, agent _: any AgentRuntime, systemPrompt _: String?, inputMessages: [InferenceMessage]) async {
        events.append("llmStart:\(inputMessages.count)")
    }

    func onLLMEnd(context _: AgentContext?, agent _: any AgentRuntime, response _: String, usage: TokenUsage?) async {
        let tokens = usage.map { "\($0.inputTokens)/\($0.outputTokens)" } ?? "none"
        events.append("llmEnd:\(tokens)")
    }

    func onGuardrailTriggered(context _: AgentContext?, guardrailName: String, guardrailType: GuardrailType, result _: GuardrailResult) async {
        events.append("guardrail:\(guardrailName):\(guardrailType.rawValue)")
    }

    func getEvents() -> [String] {
        events
    }
}

/// Records ``onToolEnd(context:agent:invocation:)`` so composite forwarding can be pinned.
private actor InvocationRecordingObserver: AgentObserver {
    var invocationNames: [String] = []

    func onToolEnd(context _: AgentContext?, agent _: any AgentRuntime, invocation: ToolInvocation) async {
        invocationNames.append(invocation.call.toolName)
    }
}

// MARK: - CompositeAgentObserverTests

@Suite("CompositeObserver Tests")
struct CompositeAgentObserverTests {
    @Test("CompositeObserver calls all registered observer")
    func compositeCallsAllHooks() async {
        // Given: Multiple recording observer
        let hooks1 = RecordingObserver()
        let hooks2 = RecordingObserver()
        let hooks3 = RecordingObserver()
        let composite = CompositeObserver(observers: [hooks1, hooks2, hooks3])
        let agent = MockAgentForAgentObserver()

        // When: Calling onAgentStart
        await composite.onAgentStart(context: nil, agent: agent, input: "test input")

        // Then: All observer should receive the call
        let events1 = await hooks1.getEvents()
        let events2 = await hooks2.getEvents()
        let events3 = await hooks3.getEvents()
        #expect(events1.contains("agentStart:test input"))
        #expect(events2.contains("agentStart:test input"))
        #expect(events3.contains("agentStart:test input"))
    }

    @Test("CompositeObserver forwards all hook methods")
    func compositeForwardsAllHookMethods() async {
        // Given: Recording observer in composite
        let observer = RecordingObserver()
        let composite = CompositeObserver(observers: [observer])
        let agent = MockAgentForAgentObserver()
        let context = AgentContext(input: "test")

        // When: Calling all hook methods
        await composite.onAgentStart(context: context, agent: agent, input: "input")
        await composite.onAgentEnd(context: context, agent: agent, result: AgentResult(output: "output"))
        await composite.onError(context: context, agent: agent, error: AgentError.invalidInput(reason: "test"))
        await composite.onHandoff(context: context, fromAgent: agent, toAgent: agent)
        let toolCall = ToolCall(toolName: "calculator", arguments: ["x": .int(5)])
        await composite.onToolStart(context: context, agent: agent, call: toolCall)
        await composite.onToolEnd(context: context, agent: agent, result: ToolResult.success(callId: toolCall.id, output: .int(10), duration: .seconds(1)))
        await composite.onLLMStart(context: context, agent: agent, systemPrompt: "You are helpful", inputMessages: [InferenceMessage]())
        await composite.onLLMEnd(context: context, agent: agent, response: "response", usage: nil)
        await composite.onGuardrailTriggered(
            context: context,
            guardrailName: "pii_filter",
            guardrailType: .output,
            result: .tripwire(message: "PII detected")
        )

        // Then: All events should be recorded
        let events = await observer.getEvents()
        #expect(events.contains("agentStart:input"))
        #expect(events.contains("agentEnd:output"))
        #expect(events.contains { $0.starts(with: "error:") })
        #expect(events.contains("handoff"))
        #expect(events.contains("toolStart:calculator"))
        #expect(events.contains("toolEnd:unknown"))
        #expect(events.contains("llmStart:0"))
        #expect(events.contains("llmEnd:none"))
        #expect(events.contains("guardrail:pii_filter:output"))
    }

    @Test("CompositeObserver forwards onToolEnd(invocation:) to children")
    func compositeForwardsToolEndInvocation() async {
        let recorder = InvocationRecordingObserver()
        let composite = CompositeObserver(observers: [recorder])
        let agent = MockAgentForAgentObserver()
        let call = ToolCall(toolName: "calculator", arguments: ["x": .int(5)])
        let invocation = ToolInvocation(
            call: call,
            duration: .seconds(1),
            outcome: .success(.int(10))
        )

        await composite.onToolEnd(context: nil, agent: agent, invocation: invocation)

        let names = await recorder.invocationNames
        #expect(names == ["calculator"])
    }
}

// MARK: - AgentObserverConcurrentExecutionTests

	@Suite("AgentObserver Concurrent Execution Tests")
	struct AgentObserverConcurrentExecutionTests {
	    @Test("Concurrent hook execution completes in parallel")
	    func concurrentHookExecution() async throws {
	        // Create a hook that tracks execution order with delays
	        actor DelayedHook: AgentObserver {
	            var start: ContinuousClock.Instant?
	            var end: ContinuousClock.Instant?

	            func onAgentStart(context _: AgentContext?, agent _: any AgentRuntime, input _: String) async {
	                start = ContinuousClock.now
	                try? await Task.sleep(for: .milliseconds(200))
	                end = ContinuousClock.now
	            }

            func getInterval() -> (start: ContinuousClock.Instant, end: ContinuousClock.Instant)? {
                guard let start, let end else { return nil }
                return (start, end)
            }
        }

        let hook1 = DelayedHook()
        let hook2 = DelayedHook()
        let hook3 = DelayedHook()

        let composite = CompositeObserver(observers: [hook1, hook2, hook3])
        let mockAgent = MockAgentForAgentObserver()

        await composite.onAgentStart(context: nil, agent: mockAgent, input: "test")

        var intervals: [(start: ContinuousClock.Instant, end: ContinuousClock.Instant)] = []
        for hook in [hook1, hook2, hook3] {
            if let interval = await hook.getInterval() {
                intervals.append(interval)
            }
        }

        #expect(intervals.count == 3)

        guard let latestStart = intervals.map(\.start).max(),
              let earliestEnd = intervals.map(\.end).min()
        else {
            Issue.record("Missing hook interval data")
            return
        }

        #expect(
            latestStart < earliestEnd,
            "Expected concurrent hook execution; intervals did not overlap."
        )
	    }
}
