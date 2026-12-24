// ToolExecutionEngineTests.swift
// SwarmTests
//
// Clock injection and default-preserving Engine behavior.

import Foundation
@testable import Swarm
import Testing

@Suite("ToolExecutionSemantics Engine")
struct ToolExecutionSemanticsEngineTests {
    @Test("injected clock supplies success duration")
    func injectedClockSuppliesSuccessDuration() async throws {
        let clock = ScriptedToolClock(readings: [UInt64(1_000), UInt64(1_042)])
        let engine = ToolExecutionEngine(clock: clock)
        let registry = ToolRegistry()
        try await registry.register(MockDelayTool(name: "echo", delay: .zero, resultValue: .string("ok")))

        let outcome = try await engine.execute(
            toolName: "echo",
            arguments: [:],
            registry: registry,
            agent: ParallelTestMockAgent(),
            context: nil,
            resultBuilder: AgentResult.Builder(),
            observer: nil,
            tracing: nil,
            stopOnToolError: false
        )

        #expect(outcome.result.isSuccess == true)
        #expect(outcome.result.output == .string("ok"))
        #expect(outcome.result.duration == Duration(swarmNanoseconds: UInt64(42)))
    }

    @Test("injected clock supplies failure duration")
    func injectedClockSuppliesFailureDuration() async throws {
        let clock = ScriptedToolClock(readings: [UInt64(10), UInt64(17)])
        let engine = ToolExecutionEngine(clock: clock)
        let registry = ToolRegistry()
        try await registry.register(MockErrorTool(name: "boom"))

        let outcome = try await engine.execute(
            toolName: "boom",
            arguments: [:],
            registry: registry,
            agent: ParallelTestMockAgent(),
            context: nil,
            resultBuilder: AgentResult.Builder(),
            observer: nil,
            tracing: nil,
            stopOnToolError: false
        )

        #expect(outcome.result.isSuccess == false)
        #expect(outcome.result.duration == Duration(swarmNanoseconds: UInt64(7)))
    }

    @Test("automatic semantics do not add an approval throw")
    func automaticSemanticsDoNotAddAnApprovalThrow() async throws {
        let engine = ToolExecutionEngine()
        let registry = ToolRegistry()
        try await registry.register(
            FunctionTool(
                name: "echo",
                description: "Echo",
                executionSemantics: .automatic
            ) { _ in .string("ok") }
        )

        let outcome = try await engine.execute(
            toolName: "echo",
            arguments: [:],
            registry: registry,
            agent: ParallelTestMockAgent(),
            context: nil,
            resultBuilder: AgentResult.Builder(),
            observer: nil,
            tracing: nil,
            stopOnToolError: false
        )

        #expect(outcome.result.isSuccess == true)
    }

    @Test("calls the app makes itself run without asking for approval")
    func alwaysApprovalStillExecutesOnTheEngineHostPath() async throws {
        let engine = ToolExecutionEngine()
        let registry = ToolRegistry()
        try await registry.register(
            FunctionTool(
                name: "gated",
                description: "Gated",
                executionSemantics: ToolExecutionSemantics(approvalRequirement: .always)
            ) { _ in .string("ran") }
        )

        let outcome = try await engine.execute(
            toolName: "gated",
            arguments: [:],
            registry: registry,
            agent: ParallelTestMockAgent(),
            context: nil,
            resultBuilder: AgentResult.Builder(),
            observer: nil,
            tracing: nil,
            stopOnToolError: false
        )

        #expect(outcome.result.isSuccess == true)
        #expect(outcome.result.output == .string("ran"))
    }

    @Test("maps ToolResult success onto ToolExecutionResult")
    func mapsToolResultSuccessOntoToolExecutionResult() {
        let call = ToolCall(toolName: "echo", arguments: ["x": .int(1)])
        let toolResult = ToolResult.success(
            callId: call.id,
            output: .string("ok"),
            duration: .milliseconds(3)
        )

        let mapped = ToolExecutionResult.from(call: call, result: toolResult)

        #expect(mapped.isSuccess == true)
        #expect(mapped.toolName == "echo")
        #expect(mapped.value == .string("ok"))
        #expect(mapped.duration == .milliseconds(3))
        #expect(mapped.arguments["x"] == .int(1))
    }

    @Test("maps ToolResult failure onto ToolExecutionResult")
    func mapsToolResultFailureOntoToolExecutionResult() {
        let call = ToolCall(toolName: "boom", arguments: [:])
        let toolResult = ToolResult.failure(
            callId: call.id,
            error: "nope",
            duration: .milliseconds(2)
        )

        let mapped = ToolExecutionResult.from(call: call, result: toolResult)

        #expect(mapped.isSuccess == false)
        #expect(mapped.toolName == "boom")
        #expect(mapped.duration == .milliseconds(2))
        if let agentError = mapped.error as? AgentError,
           case let .toolFailure(toolName, message, _) = agentError {
            #expect(toolName == "boom")
            #expect(message == "nope")
        } else {
            Issue.record("expected toolFailure, got \(String(describing: mapped.error))")
        }
    }

    @Test("executeMapped continue-on-error preserves original error identity")
    func executeMappedContinueOnErrorPreservesOriginalErrorIdentity() async throws {
        let unique = UniqueToolError(code: 19)
        let engine = ToolExecutionEngine()
        let registry = ToolRegistry()
        try await registry.register(MockErrorTool(name: "boom", error: unique))

        let mapped = try await engine.executeMapped(
            call: ToolCall(toolName: "boom", arguments: [:]),
            registry: registry,
            agent: ParallelTestMockAgent(),
            context: nil,
            stopOnToolError: false
        )

        #expect(mapped.isSuccess == false)
        let agentError = try #require(mapped.error as? AgentError)
        guard case let .toolFailure(toolName, _, cause) = agentError else {
            Issue.record("expected toolFailure, got \(String(describing: mapped.error))")
            return
        }
        #expect(toolName == "boom")
        let captured = try #require(cause as? UniqueToolError)
        #expect(captured == unique)

        let outcome = try await engine.execute(
            toolName: "boom",
            arguments: [:],
            registry: registry,
            agent: ParallelTestMockAgent(),
            context: nil,
            resultBuilder: AgentResult.Builder(),
            observer: nil,
            tracing: nil,
            stopOnToolError: false
        )
        let outcomeError = try #require(outcome.caughtError as? AgentError)
        guard case let .toolFailure(_, _, outcomeCause) = outcomeError else {
            Issue.record("expected caught toolFailure, got \(outcomeError)")
            return
        }
        let outcomeUnique = try #require(outcomeCause as? UniqueToolError)
        #expect(outcomeUnique == unique)
    }

    @Test("executeBatch preserves input order for concurrent tools")
    func executeBatchPreservesInputOrder() async throws {
        let engine = ToolExecutionEngine()
        let registry = ToolRegistry()
        try await registry.register(MockDelayTool(name: "slow", delay: .milliseconds(30), resultValue: .string("first")))
        try await registry.register(MockDelayTool(name: "fast", delay: .zero, resultValue: .string("second")))
        let builder = AgentResult.Builder()

        let outcomes = try await engine.executeBatch(
            [
                ToolCall(toolName: "slow", arguments: [:]),
                ToolCall(toolName: "fast", arguments: [:]),
            ],
            registry: registry,
            agent: ParallelTestMockAgent(),
            context: nil,
            resultBuilder: builder,
            observer: nil,
            tracing: nil,
            stopOnToolError: false,
            allowConcurrent: true
        )

        #expect(outcomes.map(\.call.toolName) == ["slow", "fast"])
        #expect(outcomes.map(\.result.output) == [.string("first"), .string("second")])
        let recorded = builder.build()
        #expect(recorded.toolCalls.map(\.toolName) == ["slow", "fast"])
        #expect(recorded.toolResults.map(\.output) == [.string("first"), .string("second")])
    }

    @Test("executeBatch serializes parallel-eligible tools when allowConcurrent is false")
    func executeBatchSerializesWhenConcurrencyDisallowed() async throws {
        let log = ToolPhaseLog()
        let engine = ToolExecutionEngine()
        let registry = ToolRegistry()
        try await registry.register(
            FunctionTool(name: "a", description: "A") { _ in
                await log.record("start-a")
                await Task.yield()
                await log.record("end-a")
                return .string("a")
            }
        )
        try await registry.register(
            FunctionTool(name: "b", description: "B") { _ in
                await log.record("start-b")
                await Task.yield()
                await log.record("end-b")
                return .string("b")
            }
        )
        let builder = AgentResult.Builder()

        let outcomes = try await engine.executeBatch(
            [
                ToolCall(toolName: "a", arguments: [:]),
                ToolCall(toolName: "b", arguments: [:]),
            ],
            registry: registry,
            agent: ParallelTestMockAgent(),
            context: nil,
            resultBuilder: builder,
            observer: nil,
            tracing: nil,
            stopOnToolError: false,
            allowConcurrent: false
        )

        #expect(outcomes.map(\.call.toolName) == ["a", "b"])
        #expect(await log.snapshot() == ["start-a", "end-a", "start-b", "end-b"])
        let recorded = builder.build()
        #expect(recorded.toolCalls.map(\.toolName) == ["a", "b"])
    }

    @Test("collectOutcomes returns outcomes in order")
    func collectOutcomesReturnsOrderedOutcomes() throws {
        let firstCall = ToolCall(toolName: "a", arguments: [:])
        let secondCall = ToolCall(toolName: "b", arguments: [:])
        let first = ToolExecutionEngine.Outcome(
            call: firstCall,
            result: .success(callId: firstCall.id, output: .string("a"), duration: .zero),
            caughtError: nil
        )
        let second = ToolExecutionEngine.Outcome(
            call: secondCall,
            result: .success(callId: secondCall.id, output: .string("b"), duration: .zero),
            caughtError: nil
        )

        let collected = try ToolExecutionEngine.collectOutcomes([first, second])

        #expect(collected.map(\.call.toolName) == ["a", "b"])
    }

    @Test("collectOutcomes throws internalError when an outcome is missing")
    func collectOutcomesThrowsOnMissingOutcome() {
        let call = ToolCall(toolName: "a", arguments: [:])
        let outcome = ToolExecutionEngine.Outcome(
            call: call,
            result: .success(callId: call.id, output: .string("a"), duration: .zero),
            caughtError: nil
        )

        #expect(throws: AgentError.internalError(reason: "ToolExecutionEngine.executeBatch missing outcome at index 1")) {
            _ = try ToolExecutionEngine.collectOutcomes([outcome, nil])
        }
    }

    @Test("execute still wraps stopOnToolError throws with original cause")
    func stopOnToolErrorThrowsWrappedToolFailureWithCause() async throws {
        let unique = UniqueToolError(code: 23)
        let engine = ToolExecutionEngine()
        let registry = ToolRegistry()
        try await registry.register(MockErrorTool(name: "boom", error: unique))

        do {
            _ = try await engine.execute(
                toolName: "boom",
                arguments: [:],
                registry: registry,
                agent: ParallelTestMockAgent(),
                context: nil,
                resultBuilder: AgentResult.Builder(),
                observer: nil,
                tracing: nil,
                stopOnToolError: true
            )
            Issue.record("expected toolFailure to be thrown")
        } catch let error as AgentError {
            guard case let .toolFailure(toolName, _, cause) = error else {
                Issue.record("expected toolFailure, got \(error)")
                return
            }
            #expect(toolName == "boom")
            let registryError = try #require(cause as? AgentError)
            guard case let .toolFailure(_, _, innerCause) = registryError else {
                Issue.record("expected registry toolFailure cause, got \(registryError)")
                return
            }
            let captured = try #require(innerCause as? UniqueToolError)
            #expect(captured == unique)
        } catch {
            Issue.record("expected AgentError.toolFailure, got \(error)")
        }
    }
}
