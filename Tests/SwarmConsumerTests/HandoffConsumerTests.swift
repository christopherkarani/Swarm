import Swarm
import SwarmTesting
import Testing

private actor HandoffLog: AgentObserver {
    private(set) var targets: [String] = []

    func onHandoff(context _: AgentContext?, fromAgent _: any AgentRuntime, toAgent: any AgentRuntime) async {
        targets.append(toAgent.configuration.name)
    }
}

@Suite("Handoffs from an app's point of view")
struct HandoffConsumerTests {
    private func makeTriage() throws -> Agent {
        let billing = try Agent(
            "Handle billing.",
            configuration: AgentConfiguration.default.name("Billing"),
            inferenceProvider: ScriptedProvider("Refunded.")
        )
        return try Agent(
            "Route to a specialist.",
            configuration: AgentConfiguration.default.name("Triage"),
            inferenceProvider: ScriptedProvider(.toolCall("handoff_to_billing", ["reason": "Charged twice"])),
            handoffs: [billing.asHandoff()]
        )
    }

    @Test("The event says why the model handed off")
    func reason() async throws {
        var handoffs: [String] = []
        for try await event in try makeTriage().stream("I was charged twice") {
            if case .handoff(.requested(let from, let to, let reason)) = event {
                handoffs.append("\(from) > \(to): \(reason ?? "-")")
            }
        }

        #expect(handoffs == ["Triage > Billing: Charged twice"])
    }

    @Test("An observer without the reason parameter still hears about handoffs")
    func olderObserver() async throws {
        let log = HandoffLog()

        _ = try await makeTriage().run("I was charged twice", observer: log)

        #expect(await log.targets == ["Billing"])
    }
}
