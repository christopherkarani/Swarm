#if SWARM_INTEGRATIONS && canImport(Membrane)
import Foundation
@testable import Swarm
import Testing

/// What the model can reach when Membrane shortens results and hides tools.
@Suite("Membrane model access", .ephemeralDefaultStores)
struct MembraneModelAccessTests {
    private static let longResult = String(repeating: "head ", count: 200) + "needle-at-the-end"

    // MARK: - Shortened results

    @Test("resolve_pointer is offered once a result was shortened, below the JIT threshold")
    func shortenedResultComesWithResolvePointer() async throws {
        let provider = MockInferenceProvider()
        await provider.setToolCallResponses([
            call("lookup"),
            InferenceResponse(content: "done", finishReason: .completed),
        ])
        let agent = try makeAgent(provider: provider)

        _ = try await agent.run("go")

        let calls = await provider.toolCallMessageCalls
        try #require(calls.count == 2)
        #expect(calls[0].tools.map(\.name) == ["lookup"])
        #expect(calls[1].tools.map(\.name) == ["lookup", MembraneInternalToolName.resolvePointer])
        let sent = try #require(calls[1].messages.last { $0.role == .tool }?.content)
        #expect(sent.contains(MembraneInternalToolName.resolvePointer))
        #expect(!sent.contains("needle-at-the-end"))
    }

    @Test("a later turn of the session sees the full result")
    func laterTurnSeesFullResult() async throws {
        let provider = MockInferenceProvider()
        await provider.setToolCallResponses([
            call("lookup"),
            InferenceResponse(content: "done", finishReason: .completed),
            InferenceResponse(content: "again", finishReason: .completed),
        ])
        let agent = try makeAgent(provider: provider)
        let session = InMemorySession()

        _ = try await agent.run("go", session: session)
        _ = try await agent.run("and now?", session: session)

        let messages = try #require(await provider.toolCallMessageCalls.last?.messages)
        let result = try #require(messages.first { $0.role == .tool }?.content)
        #expect(result == Self.longResult)
    }

    @Test("a failing plan sends full results, because it offers no resolve_pointer")
    func failingPlanSendsFullResults() async throws {
        let provider = MockInferenceProvider()
        await provider.setToolCallResponses([
            call("lookup"),
            InferenceResponse(content: "done", finishReason: .completed),
        ])
        let agent = try makeAgent(provider: provider)
            .environment(\.membrane, MembraneEnvironment(adapter: PlanFailingAdapter()))

        _ = try await agent.run("go")

        let messages = try #require(await provider.toolCallMessageCalls.last?.messages)
        #expect(messages.last { $0.role == .tool }?.content == Self.longResult)
    }

    @Test("the session adapter offers resolve_pointer below the JIT threshold")
    func sessionAdapterOffersResolvePointer() async throws {
        let adapter = try #require(MembraneEnvironment.contextCoreSession().adapter)
        let schemas = [ToolSchema(name: "lookup", description: "Looks up", parameters: [])]

        let before = try await adapter.plan(prompt: "p", toolSchemas: schemas, profile: .balanced)
        _ = try await adapter.transformToolResult(toolName: "lookup", output: Self.longResult, profile: .balanced)
        let after = try await adapter.plan(prompt: "p", toolSchemas: schemas, profile: .balanced)

        #expect(before.toolSchemas.map(\.name) == ["lookup"])
        #expect(after.toolSchemas.map(\.name) == ["lookup", MembraneInternalToolName.resolvePointer])
    }

    // MARK: - Hidden tools

    @Test("the model learns hidden tools by name and purpose, and keeps every handoff")
    func hiddenToolsAreListedAndHandoffsStay() async throws {
        let provider = MockInferenceProvider()
        await provider.setToolCallResponses([
            InferenceResponse(
                toolCalls: [.init(
                    id: "load",
                    name: MembraneInternalToolName.loadToolSchema,
                    arguments: ["tool_name": .string("tool_13")]
                )],
                finishReason: .toolCall
            ),
            InferenceResponse(content: "done", finishReason: .completed),
        ])
        let target = try Agent("Target", configuration: AgentConfiguration(name: "target"), inferenceProvider: provider)
        let agent = try Agent(
            tools: (0 ..< 14).map {
                MockTool(name: String(format: "tool_%02d", $0), description: "Does job \($0)")
            },
            instructions: "Test",
            configuration: AgentConfiguration(name: "source", defaultTracingEnabled: false),
            inferenceProvider: provider,
            handoffs: [AnyHandoffConfiguration(targetAgent: target, toolNameOverride: "zz_handoff")]
        )

        _ = try await agent.run("go")

        let calls = await provider.toolCallMessageCalls
        try #require(calls.count == 2)
        let offered = calls[0].tools
        #expect(offered.contains { $0.name == "zz_handoff" })
        #expect(!offered.contains { $0.name == "tool_13" })
        let listing = try loaderListing(in: offered)
        for index in 6 ..< 14 {
            #expect(listing.contains(String(format: "- tool_%02d: Does job \(index)", index)))
        }
        #expect(!listing.contains("tool_00"))
        #expect(calls[1].tools.contains { $0.name == "tool_13" })
        #expect(try !loaderListing(in: calls[1].tools).contains("tool_13"))
    }

    @Test("the listing stays bounded and unlisted tools can be found", arguments: [
        ContextProfile.strict4k, ContextProfile.balanced,
    ])
    func listingIsBounded(profile: ContextProfile) async throws {
        var schemas = (0 ..< 500).map {
            ToolSchema(
                name: String(format: "generic_tool_%03d", $0),
                description: String(repeating: "wordy ", count: 100),
                parameters: []
            )
        }
        schemas.append(ToolSchema(name: "zebra", description: "Converts currency amounts", parameters: []))

        let adapters: [any MembraneAgentAdapter] = [
            DefaultMembraneAgentAdapter(),
            try #require(MembraneEnvironment.contextCoreSession().adapter),
        ]
        for adapter in adapters {
            let planned = try await adapter.plan(prompt: "p", toolSchemas: schemas, profile: profile)
            let listing = try loaderListing(in: planned.toolSchemas)
            #expect(listing.count < 4500)
            #expect(listing.contains("more tools are not listed"))
            #expect(!listing.contains("zebra"))

            let reply = try await adapter.handleInternalToolCall(
                name: MembraneInternalToolName.loadToolSchema,
                arguments: ["tool_name": .string("currency")]
            )
            #expect(reply?.contains("- zebra: Converts currency amounts") == true)

            _ = try await adapter.handleInternalToolCall(
                name: MembraneInternalToolName.addTools,
                arguments: ["tool_names": .array([.string("zebra"), .string("missing")])]
            )
            let replanned = try await adapter.plan(prompt: "p", toolSchemas: schemas, profile: profile)
            #expect(replanned.toolSchemas.contains { $0.name == "zebra" })
        }
    }

    // MARK: - Helpers

    private func makeAgent(provider: MockInferenceProvider) throws -> Agent {
        try Agent(
            tools: [MockTool(name: "lookup", result: .string(Self.longResult))],
            instructions: "Test",
            configuration: AgentConfiguration(name: "membrane-access", defaultTracingEnabled: false),
            inferenceProvider: provider
        )
    }

    private func call(_ name: String) -> InferenceResponse {
        InferenceResponse(toolCalls: [.init(id: "call-1", name: name, arguments: [:])], finishReason: .toolCall)
    }

    private func loaderListing(in schemas: [ToolSchema]) throws -> String {
        let loader = try #require(schemas.first { $0.name == MembraneInternalToolName.loadToolSchema })
        return try #require(loader.parameters.first).description
    }
}

private struct PlanFailingAdapter: MembraneAgentAdapter {
    struct Failure: Error {}

    func plan(
        prompt _: String,
        toolSchemas _: [ToolSchema],
        profile _: ContextProfile
    ) async throws -> MembranePlannedBoundary {
        throw Failure()
    }

    func transformToolResult(
        toolName _: String,
        output _: String,
        profile _: ContextProfile
    ) async throws -> MembraneToolResultBoundary {
        MembraneToolResultBoundary(textForConversation: "short", pointerID: "ptr_1")
    }

    func handleInternalToolCall(name _: String, arguments _: [String: SendableValue]) async throws -> String? {
        nil
    }

    func restore(checkpointData _: Data?) async throws {}

    func snapshotCheckpointData() async throws -> Data? {
        nil
    }
}
#endif
