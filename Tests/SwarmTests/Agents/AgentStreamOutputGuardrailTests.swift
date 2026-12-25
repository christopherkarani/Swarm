import Foundation
@testable import Swarm
import Testing

@Suite("Agent stream output guardrails", .ephemeralDefaultStores)
struct AgentStreamOutputGuardrailTests {

    @Test("A tripped output guardrail leaks no tokens to the stream")
    func trippedGuardrailLeaksNoTokens() async throws {
        let agent = try Agent(
            instructions: "Answer.",
            configuration: Self.configuration(name: "agent"),
            inferenceProvider: MockInferenceProvider(responses: ["my SSN is 123-45-6789"]),
            outputGuardrails: [Self.noSSN]
        )

        let events = await Self.collectUntilFailure(agent.stream("tell me"))

        #expect(Self.tokens(in: events).isEmpty)
        #expect(events.contains { if case .lifecycle(.failed) = $0 { true } else { false } })
    }

    @Test("A passing output guardrail releases every token before completion")
    func passingGuardrailReleasesTokens() async throws {
        let agent = try Agent(
            instructions: "Answer.",
            configuration: Self.configuration(name: "agent"),
            inferenceProvider: MockInferenceProvider(responses: ["all clear"]),
            outputGuardrails: [Self.noSSN]
        )

        let events = try await agent.stream("tell me").collect()

        #expect(Self.tokens(in: events).joined() == "all clear")
        let lastToken = try #require(events.lastIndex { if case .output(.token) = $0 { true } else { false } })
        let completed = try #require(events.firstIndex { if case .lifecycle(.completed) = $0 { true } else { false } })
        #expect(lastToken < completed)
    }

    @Test("Handoff target tokens wait for the streaming agent's output guardrails")
    func handoffTargetTokensWaitForParentGuardrails() async throws {
        let target = try Agent(
            instructions: "Answer.",
            configuration: Self.configuration(name: "target"),
            inferenceProvider: MockInferenceProvider(responses: ["my SSN is 123-45-6789"])
        )
        let sourceProvider = MockInferenceProvider()
        await sourceProvider.setToolCallResponses([
            InferenceResponse(
                content: nil,
                toolCalls: [
                    InferenceResponse.ParsedToolCall(id: "call_handoff", name: "handoff_to_target", arguments: [:]),
                ],
                finishReason: .toolCall,
                usage: nil
            ),
        ])
        let source = try Agent(
            instructions: "Route.",
            configuration: Self.configuration(name: "source"),
            inferenceProvider: sourceProvider,
            outputGuardrails: [Self.noSSN],
            handoffs: [
                AnyHandoffConfiguration(HandoffConfiguration(targetAgent: target, toolNameOverride: "handoff_to_target")),
            ]
        )

        let events = await Self.collectUntilFailure(source.stream("tell me"))

        #expect(Self.tokens(in: events).isEmpty)
    }

    @Test("A recoverable tool failure in the handoff target does not release its tokens early")
    func targetToolFailureDoesNotReleaseHandoffTokens() async throws {
        let targetProvider = MockInferenceProvider(responses: ["my SSN is 123-45-6789"])
        await targetProvider.setToolCallResponses([Self.toolCallResponse(id: "call_fail", name: "failing_tool")])
        let target = try Agent(
            tools: [FailingTool()],
            instructions: "Answer.",
            configuration: Self.configuration(name: "target"),
            inferenceProvider: targetProvider
        )
        let source = try await Self.handoffSource(to: target, toolCalls: [])

        let events = await Self.collectUntilFailure(source.stream("tell me"))

        #expect(Self.tokens(in: events).isEmpty)
        #expect(Self.lastTerminal(in: events).map(Self.isFailed) == true)
    }

    @Test("A recoverable tool failure before the handoff does not release the target's tokens early")
    func sourceToolFailureDoesNotReleaseHandoffTokens() async throws {
        let target = try Agent(
            instructions: "Answer.",
            configuration: Self.configuration(name: "target"),
            inferenceProvider: MockInferenceProvider(responses: ["my SSN is 123-45-6789"])
        )
        let source = try await Self.handoffSource(
            to: target,
            toolCalls: [Self.toolCallResponse(id: "call_fail", name: "failing_tool")],
            tools: [FailingTool()]
        )

        let events = await Self.collectUntilFailure(source.stream("tell me"))

        #expect(Self.tokens(in: events).isEmpty)
        #expect(Self.lastTerminal(in: events).map(Self.isFailed) == true)
    }

    @Test("A recoverable tool failure neither drops held tokens nor ends the guarded stream")
    func recoverableToolFailureKeepsHeldTokens() async throws {
        let provider = ScriptedToolStreamingProvider(scripts: [
            [
                .outputChunk("Let me check. "),
                .toolCallsCompleted([
                    InferenceResponse.ParsedToolCall(id: "call_fail", name: "failing_tool", arguments: [:]),
                ]),
            ],
            [.outputChunk("All done")],
        ])
        let agent = try Agent(
            tools: [FailingTool()],
            instructions: "Answer.",
            configuration: Self.configuration(name: "agent").maxIterations(3),
            inferenceProvider: provider,
            outputGuardrails: [Self.noSSN]
        )

        let events = try await agent.stream("tell me").collect()

        #expect(Self.tokens(in: events).joined() == "Let me check. All done")
        let completedCount = events.count { if case .lifecycle(.completed) = $0 { true } else { false } }
        #expect(completedCount == 1)
        let lastTerminal = try #require(Self.lastTerminal(in: events))
        #expect(!Self.isFailed(lastTerminal))
    }

    @Test("Cancelling a run during a tool call still ends the guarded stream with .failed")
    func cancelDuringToolCallEmitsFailed() async throws {
        let provider = ScriptedToolStreamingProvider(scripts: [
            [
                .outputChunk("Let me check. "),
                .toolCallsCompleted([
                    InferenceResponse.ParsedToolCall(id: "call_slow", name: "slow_tool", arguments: [:]),
                ]),
            ],
            [.outputChunk("All done")],
        ])
        let (toolStarted, toolStartedContinuation) = AsyncStream<Void>.makeStream()
        // Sleeps in a detached task so cancellation cannot end the call early:
        // the run settles while the tool call is still open.
        let slowTool = MockTool(name: "slow_tool") { _ in
            toolStartedContinuation.yield()
            try await Task.detached { try await Task.sleep(for: .seconds(2)) }.value
            return .string("late")
        }
        let agent = try Agent(
            tools: [slowTool],
            instructions: "Answer.",
            configuration: Self.configuration(name: "agent").maxIterations(3),
            inferenceProvider: provider,
            outputGuardrails: [Self.noSSN]
        )

        let collector = Task { await Self.collectUntilFailure(agent.stream("tell me")) }
        var startedIterator = toolStarted.makeAsyncIterator()
        await startedIterator.next()
        await agent.cancel()
        let events = await collector.value

        #expect(Self.tokens(in: events).isEmpty)
        #expect(events.contains { if case .tool(.started) = $0 { true } else { false } })
        #expect(Self.lastTerminal(in: events).map(Self.isFailed) == true)
    }

    @Test("An unmatched onAgentEnd does not release held tokens")
    func unmatchedAgentEndDoesNotReleaseTokens() async throws {
        let (stream, continuation) = AsyncThrowingStream<AgentEvent, any Error>.makeStream()
        let observer = EventStreamObserver(continuation: continuation, holdsOutputTokens: true)
        let agent = MockAgentRuntime()

        await observer.onOutputToken(context: nil, agent: agent, token: "held")
        // An end with no open run (e.g. a custom runtime that never reported a start).
        await observer.onAgentEnd(context: nil, agent: agent, result: AgentResult(output: "stray"))
        continuation.finish()

        let events = try await stream.collect()
        #expect(Self.tokens(in: events).isEmpty)
        #expect(!events.contains { if case .lifecycle(.completed) = $0 { true } else { false } })
    }

    @Test("Without output guardrails tokens still stream before completion")
    func noGuardrailsStreamsLive() async throws {
        let agent = try Agent(
            instructions: "Answer.",
            configuration: Self.configuration(name: "agent"),
            inferenceProvider: MockInferenceProvider(responses: ["hello"])
        )

        let events = try await agent.stream("tell me").collect()

        #expect(Self.tokens(in: events).joined() == "hello")
    }

    // MARK: - Nested runs

    @Test("A blocked handoff reply reaches the stream in no event at all")
    func blockedHandoffReplyNeverReachesStream() async throws {
        let target = try Self.answering("target", with: "my SSN is 123-45-6789")
        let source = try await Self.handoffSource(to: target, toolCalls: [])

        let events = await Self.collectUntilFailure(source.stream("tell me"))

        #expect(!events.contains { String(describing: $0).contains("123-45-6789") })
        #expect(Self.lifecycleNames(in: events) == ["started", "failed"])
        #expect(Self.handoffs(in: events) == ["source->target"])
    }

    @Test("Nested handoffs stream one start and one end, both for the outer run", arguments: [true, false])
    func nestedHandoffsReportOneRun(isGuarded: Bool) async throws {
        let last = try Self.answering("last", with: "all clear")
        let middle = try await Self.handoffSource(name: "middle", to: last, toolCalls: [], guardrails: [])
        let source = try await Self.handoffSource(
            to: middle,
            toolCalls: [],
            guardrails: isGuarded ? [Self.noSSN] : []
        )
        let observer = RunRecorder()

        let events = try await source.stream("tell me", session: nil, observer: observer).collect()

        #expect(Self.lifecycleNames(in: events) == ["started", "completed"])
        #expect(Self.handoffs(in: events) == ["source->middle", "middle->last"])
        #expect(Self.tokens(in: events).joined() == "all clear")
        let end = try #require(events.last)
        guard case let .lifecycle(.completed(result)) = end else {
            Issue.record("The stream should end with .completed, not \(end)")
            return
        }
        #expect(result.output == "all clear")
        // Observers other than the stream still see every agent's run.
        #expect(await observer.started == ["source", "middle", "last"])
        #expect(await observer.ended == ["last", "middle", "source"])
    }

    @Test("Text blocked by the handoff target's own guardrail never reaches an unguarded source's stream")
    func targetGuardrailHoldsItsTokens() async throws {
        let target = try Self.answering("target", with: "my SSN is 123-45-6789", guardrails: [Self.noSSN])
        let source = try await Self.handoffSource(to: target, toolCalls: [], guardrails: [])

        let events = await Self.collectUntilFailure(source.stream("tell me"))

        #expect(!events.contains { String(describing: $0).contains("123-45-6789") })
        #expect(Self.lifecycleNames(in: events) == ["started", "failed"])
    }

    @Test("A passing guardrail on the handoff target releases its tokens")
    func targetGuardrailReleasesItsTokens() async throws {
        let target = try Self.answering("target", with: "all clear", guardrails: [Self.noSSN])
        let source = try await Self.handoffSource(to: target, toolCalls: [], guardrails: [])

        let events = try await source.stream("tell me").collect()

        #expect(Self.tokens(in: events).joined() == "all clear")
        #expect(Self.lifecycleNames(in: events) == ["started", "completed"])
    }

    @Test("An agent used as a tool adds no run events to the stream")
    func agentToolAddsNoRunEvents() async throws {
        let helper = try Self.answering("helper", with: "helper reply")
        let provider = MockInferenceProvider()
        await provider.setToolCallResponses([
            InferenceResponse(
                toolCalls: [.init(id: "call_helper", name: "helper", arguments: ["input": .string("go")])],
                finishReason: .toolCall
            ),
            InferenceResponse(content: "all clear", finishReason: .completed),
        ])
        let agent = try Agent(
            tools: [helper.asTool(name: "helper")],
            instructions: "Delegate.",
            configuration: Self.configuration(name: "agent"),
            inferenceProvider: provider
        )

        let events = try await agent.stream("tell me").collect()

        #expect(Self.lifecycleNames(in: events) == ["started", "completed"])
    }

    // MARK: - Helpers

    private static func answering(
        _ name: String,
        with reply: String,
        guardrails: [any OutputGuardrail] = []
    ) throws -> Agent {
        try Agent(
            instructions: "Answer.",
            configuration: configuration(name: name),
            inferenceProvider: MockInferenceProvider(responses: [reply]),
            outputGuardrails: guardrails
        )
    }

    /// Start and end events, in order. Iterations are left out.
    private static func lifecycleNames(in events: [AgentEvent]) -> [String] {
        events.compactMap { event in
            switch event {
            case .lifecycle(.started): "started"
            case .lifecycle(.completed): "completed"
            case .lifecycle(.failed): "failed"
            default: nil
            }
        }
    }

    private static func handoffs(in events: [AgentEvent]) -> [String] {
        events.compactMap { event in
            if case let .handoff(.requested(from, to, _)) = event { "\(from)->\(to)" } else { nil }
        }
    }

    private static let noSSN = OutputGuard("no_ssn") { output in
        output.contains("SSN") ? .tripwire(message: "PII detected") : .passed()
    }

    private static func configuration(name: String) -> AgentConfiguration {
        AgentConfiguration(name: name, defaultTracingEnabled: false).enableStreaming(true)
    }

    private static func collectUntilFailure(_ stream: AsyncThrowingStream<AgentEvent, Error>) async -> [AgentEvent] {
        var events: [AgentEvent] = []
        do {
            for try await event in stream {
                events.append(event)
            }
            Issue.record("Expected the output guardrail to fail the run")
        } catch {}
        return events
    }

    private static func toolCallResponse(id: String, name: String) -> InferenceResponse {
        InferenceResponse(
            content: nil,
            toolCalls: [InferenceResponse.ParsedToolCall(id: id, name: name, arguments: [:])],
            finishReason: .toolCall,
            usage: nil
        )
    }

    /// A guarded source agent that runs `toolCalls`, then hands off to `target`.
    private static func handoffSource(
        name: String = "source",
        to target: Agent,
        toolCalls: [InferenceResponse],
        tools: [any AnyJSONTool] = [],
        guardrails: [any OutputGuardrail] = [noSSN]
    ) async throws -> Agent {
        let provider = MockInferenceProvider()
        await provider.setToolCallResponses(toolCalls + [toolCallResponse(id: "call_handoff", name: "handoff_to_target")])
        return try Agent(
            tools: tools,
            instructions: "Route.",
            configuration: configuration(name: name),
            inferenceProvider: provider,
            outputGuardrails: guardrails,
            handoffs: [
                AnyHandoffConfiguration(HandoffConfiguration(targetAgent: target, toolNameOverride: "handoff_to_target")),
            ]
        )
    }

    /// The last `.completed` or `.failed` lifecycle event.
    private static func lastTerminal(in events: [AgentEvent]) -> AgentEvent? {
        events.last { event in
            switch event {
            case .lifecycle(.completed), .lifecycle(.failed): true
            default: false
            }
        }
    }

    private static func isFailed(_ event: AgentEvent) -> Bool {
        if case .lifecycle(.failed) = event { true } else { false }
    }

    private static func tokens(in events: [AgentEvent]) -> [String] {
        events.compactMap { event in
            if case let .output(.token(token)) = event { token } else { nil }
        }
    }
}

// MARK: - RunRecorder

private actor RunRecorder: AgentObserver {
    private(set) var started: [String] = []
    private(set) var ended: [String] = []

    func onAgentStart(context _: AgentContext?, agent: any AgentRuntime, input _: String) async {
        started.append(agent.name)
    }

    func onAgentEnd(context _: AgentContext?, agent: any AgentRuntime, result _: AgentResult) async {
        ended.append(agent.name)
    }
}

// MARK: - ScriptedToolStreamingProvider

/// Streams scripted tool-calling turns, one script per inference call.
///
/// A class rather than an actor: `streamWithToolCalls` is synchronous and an
/// actor here trips executor assumptions when called through an existential.
private final class ScriptedToolStreamingProvider: InferenceProvider, @unchecked Sendable {
    let capabilities: InferenceProviderCapabilities = [.streamingToolCalls]

    init(scripts: [[InferenceStreamUpdate]]) {
        self.scripts = scripts
    }

    func generate(messages _: [InferenceMessage], options _: InferenceOptions) async throws -> String {
        throw AgentError.generationFailed(reason: "Unexpected generate() call")
    }

    func generateWithToolCalls(
        messages _: [InferenceMessage],
        tools _: [ToolSchema],
        options _: InferenceOptions,
        toolExecutor _: ToolCallExecutor?
    ) async throws -> InferenceResponse {
        throw AgentError.generationFailed(reason: "Unexpected generateWithToolCalls() call")
    }

    func streamWithToolCalls(
        messages _: [InferenceMessage],
        tools _: [ToolSchema],
        options _: InferenceOptions,
        toolExecutor _: ToolCallExecutor?
    ) -> AsyncThrowingStream<InferenceStreamUpdate, Error> {
        let updates = nextScript()
        return StreamHelper.makeTrackedStream { continuation in
            for update in updates {
                continuation.yield(update)
            }
            continuation.finish()
        }
    }

    private let lock = NSLock()
    private let scripts: [[InferenceStreamUpdate]]
    private var index = 0

    private func nextScript() -> [InferenceStreamUpdate] {
        lock.lock()
        defer { lock.unlock() }
        defer { index += 1 }
        return scripts[min(index, scripts.count - 1)]
    }
}
