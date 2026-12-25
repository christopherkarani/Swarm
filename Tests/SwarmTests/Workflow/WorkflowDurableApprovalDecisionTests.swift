import Foundation
import Testing
@testable import Swarm

#if SWARM_INTEGRATIONS

/// Decision durability and approval consumption for durable tool approvals.
@Suite("Durable approval decisions are durable and one-shot")
struct WorkflowDurableApprovalDecisionTests {
    @Test("an approval is consumed by one call; a repeated identical call pauses again")
    func approvalIsOneShot() async throws {
        let counter = ApprovalToolCounter()
        let tool = makeApprovalCountingTool(name: "delete_vm", counter: counter)
        let provider = await MockInferenceProvider()
        let script: () async -> Void = {
            await provider.configureToolCallingSequence(
                toolCalls: [
                    ("delete_vm", ["id": .string("vm-1")]),
                    ("delete_vm", ["id": .string("vm-1")]),
                ],
                finalAnswer: "done"
            )
        }
        await script()
        let agent = try makeApprovalTestAgent(tools: [tool], provider: provider)
        let checkpointID = WorkflowCheckpointID("approval-one-shot")
        let workflow = Workflow()
            .step(agent)
            .durable
            .configured(id: checkpointID, store: .inMemory(), policy: .everyStep)

        await #expect(throws: WorkflowApprovalRequired.self) {
            _ = try await workflow.execute("go")
        }

        await script()
        do {
            let result = try await workflow.resume(decision: .approve, from: checkpointID)
            Issue.record("second identical call must pause again, got output \(result.output)")
        } catch let required as WorkflowApprovalRequired {
            #expect(required.toolName == "delete_vm")
        }
        #expect(await counter.count == 1)

        // The first call replays from the journal; only the second executes.
        await script()
        let result = try await workflow.resume(decision: .approve, from: checkpointID)
        #expect(result.output == "done")
        #expect(await counter.count == 2)
    }
}

#endif
