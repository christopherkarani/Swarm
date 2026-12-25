import Foundation
import Testing
@testable import Swarm

/// `Workflow.parallel` gives every child the same input; use `Job` for per-child windows.
@Suite("StoreBackedComposition Workflow cannot isolate child windows")
struct StoreBackedCompositionWorkflowCannotIsolateChildWindowsTests {
    @Test("Workflow.parallel feeds every child the previous step's full output")
    func workflowParallelSharesOneInputSnapshot() async throws {
        let researcherDump = "notes:\nalpha body\nbeta body"
        let researcher = MockAgentRuntime(response: researcherDump)
        let writerA = CapturingAgentRuntime(response: "section-a")
        let writerB = CapturingAgentRuntime(response: "section-b")

        _ = try await Workflow()
            .step(researcher)
            .parallel([writerA, writerB], merge: .indexed)
            .run("topic")

        let inputA = try #require(await writerA.inputs.first)
        let inputB = try #require(await writerB.inputs.first)

        #expect(inputA == researcherDump)
        #expect(inputB == researcherDump)
    }
}

/// Test double that records each `run` input.
actor CapturingAgentRuntime: AgentRuntime {
    nonisolated let tools: [any AnyJSONTool] = []
    nonisolated let instructions: String
    nonisolated let configuration: AgentConfiguration
    private let response: String
    private var receivedInputs: [String] = []

    init(response: String, instructions: String = "Capturing agent") {
        self.response = response
        self.instructions = instructions
        self.configuration = .default
    }

    var inputs: [String] {
        receivedInputs
    }

    func run(
        _ input: String,
        session _: (any Session)?,
        observer: (any AgentObserver)?
    ) async throws -> AgentResult {
        receivedInputs.append(input)
        await observer?.onAgentStart(context: nil, agent: self, input: input)
        let result = AgentResult(output: response)
        await observer?.onAgentEnd(context: nil, agent: self, result: result)
        return result
    }

    nonisolated func stream(
        _ input: String,
        session _: (any Session)?,
        observer _: (any AgentObserver)?
    ) -> AsyncThrowingStream<AgentEvent, Error> {
        StreamHelper.makeTrackedStream { continuation in
            continuation.yield(.lifecycle(.started(input: input)))
            continuation.yield(.lifecycle(.completed(result: AgentResult(output: self.response))))
            continuation.finish()
        }
    }

    func cancel() async {}
}
