// EventStreamObserver.swift
// Swarm Framework
//
// Internal hook implementation that pipes events to a stream continuation.

import Foundation

/// Internal hook implementation that pipes agent events to an `AsyncThrowingStream` continuation.
///
/// This serves as the bridge between the internal hook-based observation system
/// and the external stream-based observation API.
///
/// With `holdsOutputTokens`, `.output(.token)` events (and every event queued
/// behind one, to keep order) are held until the outermost run ends. They are
/// released just before `.lifecycle(.completed)`, or dropped before
/// `.lifecycle(.failed)` so a tripped output guardrail never leaks the text.
///
/// Only the streamed run itself reports `.lifecycle(.started)` and the terminal
/// event. A handoff target gets the copy from
/// ``AgentObserver/forNestedRun()``, which drops those two: a target's
/// `.completed` carries output that the outer run's guardrails haven't judged.
/// The tokens of a nested agent that has its own output guardrails are held
/// until that agent's run succeeds.
internal struct EventStreamObserver: AgentObserver {
    /// The continuation to yield events to.
    private let continuation: AsyncThrowingStream<AgentEvent, Error>.Continuation
    private let toolCallStore = ToolCallStore()
    private let tokenGate: OutputTokenGate
    private var isNested = false

    /// Creates a new event stream hook.
    /// - Parameters:
    ///   - continuation: The continuation to yield events to.
    ///   - holdsOutputTokens: Whether to hold token events until the run succeeds.
    init(
        continuation: AsyncThrowingStream<AgentEvent, Error>.Continuation,
        holdsOutputTokens: Bool = false
    ) {
        self.continuation = continuation
        tokenGate = OutputTokenGate(holdsOutermostRun: holdsOutputTokens)
    }

    /// The observer to hand to a run that happens inside the streamed run.
    fileprivate var nested: EventStreamObserver {
        var copy = self
        copy.isNested = true
        return copy
    }

    // MARK: - AgentObserver Implementation

    func onAgentStart(context _: AgentContext?, agent: any AgentRuntime, input: String) async {
        guard !isNested else {
            await tokenGate.nestedRunStarted(isGuarded: !agent.outputGuardrails.isEmpty)
            return
        }
        await tokenGate.outermostRunStarted()
        await emit(.lifecycle(.started(input: input)))
    }

    func onAgentEnd(context _: AgentContext?, agent: any AgentRuntime, result: AgentResult) async {
        await endRun(of: agent, with: .lifecycle(.completed(result: result)), succeeded: true)
    }

    func onError(context _: AgentContext?, agent: any AgentRuntime, error: Error) async {
        let agentError = error as? AgentError ?? .internalError(reason: error.localizedDescription)
        let event = AgentEvent.lifecycle(.failed(error: agentError))
        // `ToolRegistry` also reports tool failures here, and the run may
        // recover from them. Only a run-level error ends a run.
        guard !ToolErrorReporting.isReportingToolFailure else {
            await emit(event)
            return
        }
        await endRun(of: agent, with: event, succeeded: false)
    }

    func onToolStart(context _: AgentContext?, agent _: any AgentRuntime, call: ToolCall) async {
        await toolCallStore.record(call)
        await emit(.tool(.started(call: call)))
    }

    func onToolCallPartial(context _: AgentContext?, agent _: any AgentRuntime, update: PartialToolCallUpdate) async {
        await emit(.tool(.partial(update: update)))
    }

    func onToolEnd(context _: AgentContext?, agent _: any AgentRuntime, result: ToolResult) async {
        let call = await toolCallStore.take(id: result.callId)
            ?? ToolCall(id: result.callId, toolName: "unknown", arguments: [:])
        await emitToolCompletion(call: call, result: result)
    }

    func onToolEnd(context _: AgentContext?, agent _: any AgentRuntime, invocation: ToolInvocation) async {
        _ = await toolCallStore.take(id: invocation.result.callId)
        await emit(.tool(.completed(invocation)))
        await emitFailedIfNeeded(call: invocation.call, result: invocation.result)
    }

    func onToolApprovalRequested(context _: AgentContext?, agent _: any AgentRuntime, call: ToolCall) async {
        continuation.yield(.tool(.approvalRequested(call: call)))
    }

    func onThinking(context _: AgentContext?, agent _: any AgentRuntime, thought: String) async {
        await emit(.output(.thinking(thought: thought)))
    }

    func onThinkingPartial(context _: AgentContext?, agent _: any AgentRuntime, partialThought: String) async {
        await emit(.output(.thinkingPartial(partialThought)))
    }

    func onOutputToken(context _: AgentContext?, agent _: any AgentRuntime, token: String) async {
        await emit(.output(.token(token)))
    }

    func onIterationStart(context _: AgentContext?, agent _: any AgentRuntime, number: Int) async {
        await emit(.lifecycle(.iterationStarted(number: number)))
    }

    func onIterationEnd(context _: AgentContext?, agent _: any AgentRuntime, number: Int) async {
        await emit(.lifecycle(.iterationCompleted(number: number)))
    }

    func onGuardrailTriggered(context: AgentContext?, guardrailName: String, guardrailType: GuardrailType, result: GuardrailResult) async {
        await emit(.observation(.guardrailTriggered(name: guardrailName, type: guardrailType, message: result.message)))
    }

    func onHandoff(context: AgentContext?, fromAgent: any AgentRuntime, toAgent: any AgentRuntime) async {
        let fromName = fromAgent.configuration.name.isEmpty ? String(describing: type(of: fromAgent)) : fromAgent.configuration.name
        let toName = toAgent.configuration.name.isEmpty ? String(describing: type(of: toAgent)) : toAgent.configuration.name

        await emit(.handoff(.requested(from: fromName, to: toName, reason: nil)))
    }

    func onLLMStart(context: AgentContext?, agent: any AgentRuntime, systemPrompt: String?, inputMessages: [InferenceMessage]) async {
        await emit(.observation(.llmStarted(model: nil, promptTokens: nil)))
    }

    func onLLMEnd(context: AgentContext?, agent: any AgentRuntime, response: String, usage: TokenUsage?) async {
        await emit(.observation(.llmCompleted(
            model: nil,
            promptTokens: usage?.inputTokens,
            completionTokens: usage?.outputTokens,
            duration: 0 // Duration not available without explicit tracking
        )))
    }

    func onInferenceRetry(context _: AgentContext?, agent _: any AgentRuntime, attempt: Int, error: Error) async {
        await emit(.observation(.inferenceRetry(
            attempt: attempt,
            message: error.localizedDescription
        )))
    }

    private func emitToolCompletion(call: ToolCall, result: ToolResult) async {
        await emit(.tool(.completed(call: call, result: result)))
        await emitFailedIfNeeded(call: call, result: result)
    }

    private func emitFailedIfNeeded(call: ToolCall, result: ToolResult) async {
        guard !result.isSuccess else {
            return
        }
        let errorMessage = result.errorMessage ?? "Unknown error"
        await emit(.tool(.failed(
            call: call,
            error: ToolFailureCause.messageOnly(toolName: call.toolName, message: errorMessage)
        )))
    }

    private func emit(_ event: AgentEvent) async {
        for released in await tokenGate.submit(event) {
            continuation.yield(released)
        }
    }

    private func endRun(of agent: any AgentRuntime, with terminal: AgentEvent, succeeded: Bool) async {
        let released = if isNested {
            await tokenGate.nestedRunEnded(isGuarded: !agent.outputGuardrails.isEmpty, succeeded: succeeded)
        } else {
            await tokenGate.outermostRunEnded(with: terminal, succeeded: succeeded)
        }
        for event in released {
            continuation.yield(event)
        }
    }
}

extension AgentObserver {
    /// The observer to pass to a run nested in the one this observer reports on.
    ///
    /// Stream observers leave out the nested run's `.started` and terminal
    /// events. Every other observer is returned unchanged.
    func forNestedRun() -> any AgentObserver {
        switch self {
        case let stream as EventStreamObserver:
            stream.nested
        case let composite as CompositeObserver:
            CompositeObserver(observers: composite.observers.map { $0.forNestedRun() })
        default:
            self
        }
    }
}

// MARK: - ToolCallStore

private actor ToolCallStore {
    private var calls: [UUID: ToolCall] = [:]

    func record(_ call: ToolCall) {
        calls[call.id] = call
    }

    func take(id: UUID) -> ToolCall? {
        defer { calls.removeValue(forKey: id) }
        return calls[id]
    }
}

// MARK: - OutputTokenGate

/// Holds token events until the output guardrails that judge them have passed.
///
/// The outermost run and the runs nested in it share one gate. Tokens are held
/// while a run with output guardrails is open, so text that any of those
/// guardrails can still block isn't released early.
private actor OutputTokenGate {
    private let holdsOutermostRun: Bool
    private var outermostRunIsOpen = false
    private var openGuardedNestedRuns = 0
    private var held: [AgentEvent] = []

    private var holdsTokens: Bool {
        holdsOutermostRun || openGuardedNestedRuns > 0
    }

    init(holdsOutermostRun: Bool) {
        self.holdsOutermostRun = holdsOutermostRun
    }

    func outermostRunStarted() {
        outermostRunIsOpen = true
    }

    func nestedRunStarted(isGuarded: Bool) {
        if isGuarded {
            openGuardedNestedRuns += 1
        }
    }

    /// Returns the events to yield now; the rest stay queued in order.
    func submit(_ event: AgentEvent) -> [AgentEvent] {
        if holdsTokens, Self.isToken(event) {
            held.append(event)
            return []
        }
        guard held.isEmpty else {
            held.append(event)
            return []
        }
        return [event]
    }

    /// Ends a nested run. A guarded run that failed takes the held tokens with
    /// it, because its guardrails may have blocked them.
    func nestedRunEnded(isGuarded: Bool, succeeded: Bool) -> [AgentEvent] {
        guard isGuarded, openGuardedNestedRuns > 0 else {
            return []
        }
        openGuardedNestedRuns -= 1
        if !succeeded {
            held.removeAll(where: Self.isToken)
        }
        return holdsTokens ? [] : releaseHeld()
    }

    /// Ends the outermost run: releases the queue followed by `terminal`. Held
    /// tokens are released only when the run succeeded and no guarded nested
    /// run was left without a verdict.
    ///
    /// An end with no open run (a runtime outside `Agent` may end without a
    /// start) is unmatched: `terminal` queues behind held events and nothing
    /// is released, so it cannot bypass the outermost run's guardrails.
    func outermostRunEnded(with terminal: AgentEvent, succeeded: Bool) -> [AgentEvent] {
        guard outermostRunIsOpen || !holdsOutermostRun else {
            return submit(terminal)
        }
        outermostRunIsOpen = false
        if !succeeded || openGuardedNestedRuns > 0 {
            held.removeAll(where: Self.isToken)
        }
        openGuardedNestedRuns = 0
        return releaseHeld() + [terminal]
    }

    private func releaseHeld() -> [AgentEvent] {
        defer { held = [] }
        return held
    }

    private static func isToken(_ event: AgentEvent) -> Bool {
        if case .output(.token) = event { true } else { false }
    }
}
