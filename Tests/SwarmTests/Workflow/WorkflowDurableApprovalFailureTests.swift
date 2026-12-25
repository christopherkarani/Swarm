import Foundation
@testable import Swarm
import Testing

#if SWARM_INTEGRATIONS

/// An approved call runs once, however the resume that ran it ends.
@Suite("Durable approval after a failed resume", .ephemeralDefaultStores, .timeLimit(.minutes(2)))
struct WorkflowDurableApprovalFailureTests {
    private static let policies: [Workflow.Durable.CheckpointPolicy] = [.onCompletion, .everyStep]

    /// A step that asks for `calls` in order, one per turn.
    private struct ScriptedStep {
        let agent: Agent
        let provider: MockInferenceProvider
        let calls: [String]

        init(tools: [any AnyJSONTool], calls: [String]) async throws {
            provider = await MockInferenceProvider()
            agent = try makeApprovalTestAgent(tools: tools, provider: provider)
            self.calls = calls
            // A step without calls answers from the plain responses.
            await provider.setResponses(Array(repeating: "done", count: 4))
            await rewind()
        }

        /// Scripts the step's replay.
        func rewind(calls: [String]? = nil) async {
            await provider.configureToolCallingSequence(
                toolCalls: (calls ?? self.calls).map { ($0, ["id": .string("vm-1")]) },
                finalAnswer: "done"
            )
        }
    }

    private func makeGatedTool(counter: ApprovalToolCounter, gate: ApprovalToolGate) -> FunctionTool {
        FunctionTool(
            name: "delete_vm",
            description: "Ignores cancellation until released",
            executionSemantics: ToolExecutionSemantics(approvalRequirement: .always)
        ) { _ in
            await counter.increment()
            await gate.enter()
            return .string("deleted")
        }
    }

    private func expectPause(
        on toolName: String,
        sourceLocation: Testing.SourceLocation = #_sourceLocation,
        _ run: () async throws -> AgentResult
    ) async throws {
        do {
            _ = try await run()
            Issue.record("expected a pause on \(toolName)", sourceLocation: sourceLocation)
        } catch let pause as WorkflowApprovalRequired {
            #expect(pause.toolName == toolName, sourceLocation: sourceLocation)
        }
    }

    @Test("a later step's failure does not run the approved call again", arguments: policies)
    func laterStepFailure(policy: Workflow.Durable.CheckpointPolicy) async throws {
        let deletes = ApprovalToolCounter()
        let first = try await ScriptedStep(
            tools: [makeApprovalCountingTool(name: "delete_vm", counter: deletes)],
            calls: ["delete_vm"]
        )
        let second = try await ScriptedStep(tools: [], calls: [])
        let id = WorkflowCheckpointID("approval-failure-later-step")
        let workflow = Workflow().step(first.agent).step(second.agent).durable
            .configured(id: id, store: .inMemory(), policy: policy)
        try await expectPause(on: "delete_vm") { try await workflow.execute("go") }

        let failure = AgentError.generationFailed(reason: "transient")
        await second.provider.setError(failure)
        await first.rewind()
        await #expect(throws: failure) {
            _ = try await workflow.resume(decision: .approve, from: id)
        }
        #expect(await deletes.count == 1)

        await second.provider.setError(nil)
        await first.rewind()
        // Checkpointing every step saved the first step, so there is no pause left.
        let result = if policy == .everyStep {
            try await workflow.resume("go", from: id)
        } else {
            try await workflow.resume(decision: .approve, from: id)
        }
        #expect(result.output == "done")
        #expect(await deletes.count == 1)
    }

    @Test("a call that completes after the resume was cancelled is replayed", arguments: policies)
    func cancelledResumeKeepsOutcome(policy: Workflow.Durable.CheckpointPolicy) async throws {
        let deletes = ApprovalToolCounter()
        let gate = ApprovalToolGate()
        let step = try await ScriptedStep(tools: [makeGatedTool(counter: deletes, gate: gate)], calls: ["delete_vm"])
        let id = WorkflowCheckpointID("approval-failure-cancelled")
        let workflow = Workflow().step(step.agent).durable.configured(id: id, store: .inMemory(), policy: policy)
        try await expectPause(on: "delete_vm") { try await workflow.execute("go") }

        await step.rewind()
        let resume = Task { try await workflow.resume(decision: .approve, from: id) }
        await gate.waitUntilStarted(1)
        resume.cancel()
        await gate.release()
        await #expect(throws: AgentError.cancelled) { _ = try await resume.value }

        await step.rewind()
        let result = try await workflow.resume(decision: .approve, from: id)
        #expect(result.output == "done")
        #expect(result.toolResults.map(\.output) == [.string("deleted")])
        #expect(await deletes.count == 1)
    }

    @Test("a call still running when the resume ended is not run again", arguments: policies)
    func abandonedCallHasUnknownOutcome(policy: Workflow.Durable.CheckpointPolicy) async throws {
        let deletes = ApprovalToolCounter()
        let gate = ApprovalToolGate()
        let step = try await ScriptedStep(tools: [makeGatedTool(counter: deletes, gate: gate)], calls: ["delete_vm"])
        let id = WorkflowCheckpointID("approval-failure-abandoned")
        let workflow = Workflow().step(step.agent).durable.configured(id: id, store: .inMemory(), policy: policy)
        try await expectPause(on: "delete_vm") { try await workflow.execute("go") }

        await step.rewind()
        let resume = Task { try await workflow.resume(decision: .approve, from: id) }
        await gate.waitUntilStarted(1)
        resume.cancel()
        await #expect(throws: AgentError.cancelled) { _ = try await resume.value }

        await step.rewind()
        let result = try await workflow.resume(decision: .approve, from: id)
        #expect(result.toolResults.first?.errorMessage?.contains("outcome is unknown") == true)
        #expect(await deletes.count == 1)
        await gate.release()
    }

    @Test("a call that was cancelled mid-run takes a new approval to run again")
    func interruptedCallNeedsNewApproval() async throws {
        let deletes = ApprovalToolCounter()
        let gate = ApprovalToolGate()
        await gate.release()
        let tool = FunctionTool(
            name: "delete_vm",
            description: "Honors cancellation after its side effect",
            executionSemantics: ToolExecutionSemantics(approvalRequirement: .always)
        ) { _ in
            await deletes.increment()
            await gate.enter()
            if await deletes.count == 1 {
                try await Task.sleep(for: .seconds(30))
            }
            return .string("deleted")
        }
        let step = try await ScriptedStep(tools: [tool], calls: ["delete_vm"])
        let id = WorkflowCheckpointID("approval-failure-interrupted")
        let workflow = Workflow().step(step.agent).durable.configured(id: id, store: .inMemory(), policy: .everyStep)
        try await expectPause(on: "delete_vm") { try await workflow.execute("go") }

        await step.rewind()
        let resume = Task { try await workflow.resume(decision: .approve, from: id) }
        await gate.waitUntilStarted(1)
        resume.cancel()
        await #expect(throws: AgentError.cancelled) { _ = try await resume.value }

        // The model sees the unknown outcome and asks for the call once more.
        await step.rewind(calls: ["delete_vm", "delete_vm"])
        try await expectPause(on: "delete_vm") { try await workflow.resume(decision: .approve, from: id) }
        #expect(await deletes.count == 1)

        await step.rewind(calls: ["delete_vm", "delete_vm"])
        let result = try await workflow.resume(decision: .approve, from: id)
        #expect(result.output == "done")
        #expect(await deletes.count == 2)
    }

    @Test("a timed-out resume does not run the approved call again", arguments: policies)
    func timedOutResume(policy: Workflow.Durable.CheckpointPolicy) async throws {
        let deletes = ApprovalToolCounter()
        let gate = ApprovalToolGate()
        let step = try await ScriptedStep(tools: [makeGatedTool(counter: deletes, gate: gate)], calls: ["delete_vm"])
        let id = WorkflowCheckpointID("approval-failure-timeout")
        let limit = Duration.seconds(2)
        let workflow = Workflow().step(step.agent).timeout(limit).durable
            .configured(id: id, store: .inMemory(), policy: policy)
        try await expectPause(on: "delete_vm") { try await workflow.execute("go") }

        await step.rewind()
        await #expect(throws: AgentError.timeout(duration: limit)) {
            _ = try await workflow.resume(decision: .approve, from: id)
        }
        await gate.release()

        // The timed-out resume holds the run until it has saved its journal.
        var result: AgentResult?
        while result == nil {
            await step.rewind()
            do {
                result = try await workflow.resume(decision: .approve, from: id)
            } catch is WorkflowResumeConflict {
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        #expect(result?.output == "done")
        #expect(await deletes.count == 1)
    }

    @Test("every approved call of a step runs once when a later step fails")
    func severalApprovals() async throws {
        let counters = [ApprovalToolCounter(), ApprovalToolCounter()]
        let first = try await ScriptedStep(
            tools: [
                makeApprovalCountingTool(name: "delete_vm", counter: counters[0]),
                makeApprovalCountingTool(name: "delete_disk", counter: counters[1]),
            ],
            calls: ["delete_vm", "delete_disk"]
        )
        let second = try await ScriptedStep(tools: [], calls: [])
        await second.provider.setError(AgentError.generationFailed(reason: "transient"))
        let id = WorkflowCheckpointID("approval-failure-several")
        let workflow = Workflow().step(first.agent).step(second.agent).durable
            .configured(id: id, store: .inMemory(), policy: .onCompletion)

        try await expectPause(on: "delete_vm") { try await workflow.execute("go") }
        await first.rewind()
        try await expectPause(on: "delete_disk") { try await workflow.resume(decision: .approve, from: id) }
        // Failing twice keeps the journal too.
        for _ in 0 ..< 2 {
            await first.rewind()
            await #expect(throws: AgentError.self) {
                _ = try await workflow.resume(decision: .approve, from: id)
            }
        }
        await second.provider.setError(nil)
        await first.rewind()
        #expect(try await workflow.resume(decision: .approve, from: id).output == "done")
        #expect(await counters[0].count == 1)
        #expect(await counters[1].count == 1)
    }

    @Test("approving a pause twice does not grant a second run of its call")
    func repeatedApprovalGrantsOneRun() async throws {
        let deletes = ApprovalToolCounter()
        let first = try await ScriptedStep(
            tools: [makeApprovalCountingTool(name: "delete_vm", counter: deletes)],
            calls: ["delete_vm"]
        )
        let second = try await ScriptedStep(tools: [], calls: [])
        await second.provider.setError(AgentError.generationFailed(reason: "transient"))
        let id = WorkflowCheckpointID("approval-failure-repeated")
        let workflow = Workflow().step(first.agent).step(second.agent).durable
            .configured(id: id, store: .inMemory(), policy: .onCompletion)
        try await expectPause(on: "delete_vm") { try await workflow.execute("go") }

        await first.rewind()
        await #expect(throws: AgentError.self) {
            _ = try await workflow.resume(decision: .approve, from: id)
        }
        await first.rewind(calls: ["delete_vm", "delete_vm"])
        try await expectPause(on: "delete_vm") { try await workflow.resume(decision: .approve, from: id) }
        #expect(await deletes.count == 1)
    }

    @Test("approved calls in parallel branches run once when a later step fails")
    func parallelBranches() async throws {
        let counters = [ApprovalToolCounter(), ApprovalToolCounter()]
        let left = try await ScriptedStep(
            tools: [makeApprovalCountingTool(name: "delete_vm", counter: counters[0])],
            calls: ["delete_vm"]
        )
        let right = try await ScriptedStep(
            tools: [makeApprovalCountingTool(name: "delete_disk", counter: counters[1])],
            calls: ["delete_disk"]
        )
        let last = try await ScriptedStep(tools: [], calls: [])
        await last.provider.setError(AgentError.generationFailed(reason: "transient"))
        let id = WorkflowCheckpointID("approval-failure-parallel")
        let workflow = Workflow().parallel([left.agent, right.agent]).step(last.agent).durable
            .configured(id: id, store: .inMemory(), policy: .onCompletion)

        await #expect(throws: WorkflowApprovalRequired.self) { _ = try await workflow.execute("go") }
        // Either branch can pause first, and a pause can interrupt the other branch.
        var failures = 0
        var output: String?
        for _ in 0 ..< 10 where output == nil {
            await left.rewind()
            await right.rewind()
            do {
                output = try await workflow.resume(decision: .approve, from: id).output
            } catch is WorkflowApprovalRequired {
                continue
            } catch is AgentError {
                failures += 1
                await last.provider.setError(nil)
            }
        }
        #expect(output == "done")
        #expect(failures == 1)
        #expect(await counters[0].count == 1)
        #expect(await counters[1].count == 1)
    }
}

#endif
