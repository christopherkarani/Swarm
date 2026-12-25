import Foundation
@testable import Swarm
import Testing

@Suite("Agent Memory Hooks", .ephemeralDefaultStores)
struct AgentMemoryHooksTests {

    @Test("Session run with Memory-only store is a lifecycle no-op")
    func memoryWithoutLifecycleIsSessionNoOp() async throws {
        let memory = ConversationMemory()
        let provider = MockInferenceProvider(responses: ["ok"])
        let session = InMemorySession(sessionId: "memory-only-noop")
        let agent = try Agent(
            "You are helpful.",
            configuration: AgentConfiguration(name: "memory-only", defaultTracingEnabled: false),
            memory: memory,
            inferenceProvider: provider
        )

        let result = try await agent.run("hello", session: session)

        #expect(result.output == "ok")
        // Witness-based dispatch: a memory without lifecycle implementations
        // resolves hooks that wrap the protocol's no-op defaults, so the run
        // above exercises begin/end harmlessly.
        #expect(MemoryHooks.resolved(from: memory).beginMemorySession != nil)
        #expect(MemoryHooks.resolved(from: memory).endMemorySession != nil)
    }

    @Test("Agent still invokes lifecycle through resolved hooks")
    func agentInvokesLifecycleThroughHooks() async throws {
        let memory = SessionLifecycleProbeMemory()
        let provider = MockInferenceProvider(responses: ["ok"])
        let agent = try Agent(
            "You are helpful.",
            configuration: AgentConfiguration(name: "lifecycle-shim", defaultTracingEnabled: false),
            memory: memory,
            inferenceProvider: provider
        )

        _ = try await agent.run("hello", session: InMemorySession(sessionId: "lifecycle-shim"))

        #expect(await memory.beginCount == 1)
        #expect(await memory.endCount == 1)
    }

    @Test("Default memory session identity clears prior session context")
    func defaultMemorySessionIdentityClearsOnSessionSwitch() async throws {
        let provider = MockInferenceProvider(responses: ["first", "second"])
        let agent = try Agent(
            "You are helpful.",
            configuration: AgentConfiguration(name: "default-identity", defaultTracingEnabled: false)
                .sessionHistoryLimit(2),
            inferenceProvider: provider
        )

        let sessionA = InMemorySession(sessionId: "default-session-a")
        try await sessionA.addItems([
            .user("alpha-session-marker"), .assistant("noted"), .user("recent"), .assistant("recent"),
        ])
        _ = try await agent.run("turn-a", session: sessionA)

        let sessionB = InMemorySession(sessionId: "default-session-b")
        try await sessionB.addItems([
            .user("beta-session-marker"), .assistant("noted"), .user("recent"), .assistant("recent"),
        ])
        _ = try await agent.run("turn-b", session: sessionB)

        let calls = await provider.generateMessageCalls
        #expect(calls.count == 2)
        let secondPrompt = calls[1].messages.map(\.content).joined(separator: "\n")
        #expect(!secondPrompt.contains("alpha-session-marker"))
        #expect(secondPrompt.contains("beta-session-marker"))
    }

    @Test("Composite tracked session identity clears only the tracked layer")
    func compositeTrackedSessionIdentityClearsTrackedLayerOnly() async throws {
        let tracked = ConversationMemory()
        let staticLayer = ConversationMemory()
        await staticLayer.add(.user("static-layer-marker"))
        let composite = CompositeMemory([staticLayer, tracked], trackedSessionMemory: tracked)

        #expect(
            memoriesAreSameInstance(
                try #require(resolvedTrackedSessionMemory(from: composite, defaultMemory: nil)),
                tracked
            )
        )

        let provider = MockInferenceProvider(responses: ["first", "second"])
        let agent = try Agent(
            "You are helpful.",
            configuration: AgentConfiguration(name: "composite-identity", defaultTracingEnabled: false)
                .sessionHistoryLimit(2),
            memory: composite,
            inferenceProvider: provider
        )

        let sessionA = InMemorySession(sessionId: "composite-session-a")
        try await sessionA.addItems([
            .user("alpha-session-marker"), .assistant("noted"), .user("recent"), .assistant("recent"),
        ])
        _ = try await agent.run("turn-a", session: sessionA)

        let sessionB = InMemorySession(sessionId: "composite-session-b")
        try await sessionB.addItems([
            .user("beta-session-marker"), .assistant("noted"), .user("recent"), .assistant("recent"),
        ])
        _ = try await agent.run("turn-b", session: sessionB)

        let trackedContents = await tracked.allMessages().map(\.content)
        let staticContents = await staticLayer.allMessages().map(\.content)

        #expect(!trackedContents.contains(where: { $0.contains("alpha-session-marker") }))
        #expect(trackedContents.contains(where: { $0.contains("beta-session-marker") }))
        #expect(staticContents.contains(where: { $0.contains("static-layer-marker") }))
        #expect(!staticContents.contains(where: { $0.contains("alpha-session-marker") }))
    }

    @Test("A run without a session gets nothing from the tracked layer of a wrapper", arguments: [true, false])
    func runWithoutSessionDoesNotReadTrackedLayer(usesCustomWrapper: Bool) async throws {
        let tracked = ConversationMemory()
        let staticLayer = ConversationMemory()
        await staticLayer.add(.user("static-layer-marker"))
        let memory: any Memory = usesCustomWrapper
            ? TrackingWrapperMemory(tracked: tracked, other: staticLayer)
            : CompositeMemory([staticLayer, tracked], trackedSessionMemory: tracked)
        let provider = MockInferenceProvider(responses: ["first", "second", "third"])
        let agent = try Agent(
            "You are helpful.",
            configuration: AgentConfiguration(name: "tracked-sessionless", defaultTracingEnabled: false)
                .sessionHistoryLimit(2),
            memory: memory,
            inferenceProvider: provider
        )
        let session = InMemorySession(sessionId: "tracked-session")
        try await session.addItems([
            .user("alpha-session-marker"), .assistant("noted"), .user("recent"), .assistant("recent"),
        ])

        _ = try await agent.run("with a session", session: session)
        _ = try await agent.run("alpha-session-marker?")
        _ = try await agent.run("with a session again", session: session)

        let prompts = await provider.generateMessageCalls.map { call in
            call.messages.dropLast().map(\.content).joined(separator: "\n")
        }
        try #require(prompts.count == 3)
        #expect(prompts[0].contains("alpha-session-marker"))
        #expect(!prompts[1].contains("alpha-session-marker"))
        #expect(prompts[1].contains("static-layer-marker"))
        // The session gets its older turns back.
        #expect(prompts[2].contains("alpha-session-marker"))
    }

    @Test("Agent uses prompt descriptor fields from resolved hooks")
    func agentUsesPromptDescriptorFromHooks() async throws {
        let memory = TitledMemory(context: "titled-context-marker")
        let provider = MockInferenceProvider(responses: ["ok"])
        let agent = try Agent(
            "You are helpful.",
            configuration: AgentConfiguration(name: "prompt-hooks", defaultTracingEnabled: false),
            memory: memory,
            inferenceProvider: provider
        )

        _ = try await agent.run("hello")

        let messages = try #require(await provider.generateMessageCalls.last?.messages)
        #expect(messages.map(\.role) == [.system, .user, .user])
        // The app wrote the guidance. The recalled text can come from anywhere.
        #expect(messages[0].content.contains("Treat hooks as primary."))
        #expect(!messages[0].content.contains("titled-context-marker"))
        #expect(messages[1].content.contains("Custom Hook Title"))
        #expect(messages[1].content.contains("titled-context-marker"))
        #expect(messages[2].content == "hello")
    }
}

private actor SessionLifecycleProbeMemory: Memory {
    private(set) var beginCount = 0
    private(set) var endCount = 0

    var count: Int { get async { 0 } }
    var isEmpty: Bool { get async { true } }

    func add(_ message: MemoryMessage) async {
        _ = message
    }

    func context(for query: String, tokenLimit: Int) async -> String {
        _ = query
        _ = tokenLimit
        return ""
    }

    func allMessages() async -> [MemoryMessage] { [] }
    func clear() async {}

    func beginMemorySession() async {
        beginCount += 1
    }

    func endMemorySession() async {
        endCount += 1
    }
}

private actor TitledMemory: Memory {
    nonisolated let memoryPromptTitle = "Custom Hook Title"
    nonisolated let memoryPromptGuidance: String? = "Treat hooks as primary."
    nonisolated let memoryPriority: MemoryPriorityHint = .primary

    nonisolated var memoryPromptMetadata: MemoryPromptMetadata? {
        MemoryPromptMetadata(
            title: memoryPromptTitle,
            guidance: memoryPromptGuidance,
            priority: memoryPriority
        )
    }

    private let contextText: String

    init(context: String) {
        self.contextText = context
    }

    var count: Int { get async { 1 } }
    var isEmpty: Bool { get async { false } }

    func add(_ message: MemoryMessage) async {
        _ = message
    }

    func context(for query: String, tokenLimit: Int) async -> String {
        _ = query
        _ = tokenLimit
        return contextText
    }

    func allMessages() async -> [MemoryMessage] { [] }
    func clear() async {}
}

/// An app's own wrapper that names one of its layers as the tracked one.
private actor TrackingWrapperMemory: Memory {
    nonisolated let trackedSessionMemory: (any Memory)?
    private let tracked: ConversationMemory
    private let other: ConversationMemory

    init(tracked: ConversationMemory, other: ConversationMemory) {
        self.tracked = tracked
        self.other = other
        trackedSessionMemory = tracked
    }

    var count: Int { get async { await tracked.count + other.count } }
    var isEmpty: Bool { get async { await count == 0 } }

    func add(_ message: MemoryMessage) async {
        await tracked.add(message)
    }

    func context(for query: String, tokenLimit: Int) async -> String {
        let first = await tracked.context(for: query, tokenLimit: tokenLimit)
        let second = await other.context(for: query, tokenLimit: tokenLimit)
        return first + "\n" + second
    }

    func allMessages() async -> [MemoryMessage] {
        await tracked.allMessages() + other.allMessages()
    }

    func clear() async {
        await tracked.clear()
        await other.clear()
    }
}
