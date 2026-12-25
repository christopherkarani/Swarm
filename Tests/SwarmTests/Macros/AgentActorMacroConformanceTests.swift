@testable import Swarm
import Testing

private struct EchoTypedTool: Tool, Sendable {
    struct Input: Codable, Sendable {
        let text: String
    }

    struct Output: Codable, Sendable {
        let echoed: String
    }

    let name: String = "echo"
    let description: String = "Echoes input text."
    let parameters: [ToolParameter] = [
        ToolParameter(
            name: "text",
            description: "Text to echo.",
            type: .string,
            isRequired: true
        )
    ]

    func execute(_ input: Input) async throws -> Output {
        Output(echoed: input.text)
    }
}

@AgentActor(instructions: "You are an echo agent.")
actor MacroEchoAgent {
    func process(_ input: String) async throws -> String {
        "Echo: \(input)"
    }
}

@AgentActor("""
    Rule one: say "hi".
      Rule two.\tTabbed \
    and joined.

    Rule three: C:\\temp.
    """)
actor MacroMultilineAgent {
    func process(_ input: String) async throws -> String { input }
}

@AgentActor(instructions: #"Raw \n stays, "quotes" too.\#nNext line."#)
actor MacroRawStringAgent {
    func process(_ input: String) async throws -> String { input }
}

@Suite("AgentActor macro conformance")
struct AgentActorMacroConformanceTests {
    @Test("Conforms to AgentRuntime and supports session/observer signatures")
    func runSupportsSessionAndHooks() async throws {
        let agent: any AgentRuntime = MacroEchoAgent()
        let session = InMemorySession()

        let result = try await agent.run("hi", session: session, observer: nil)
        #expect(result.output == "Echo: hi")

        let items = try await session.getItems(limit: nil)
        #expect(items.count == 2)
        #expect(items.first?.role == .user)
        #expect(items.first?.content == "hi")
        #expect(items.last?.role == .assistant)
        #expect(items.last?.content == "Echo: hi")
    }

    @Test("Keeps multi-line, escaped, and raw instructions exactly as written")
    func keepsWholeInstructions() {
        let multiline = "Rule one: say \"hi\".\n  Rule two.\tTabbed and joined.\n\nRule three: C:\\temp."
        #expect(MacroMultilineAgent().instructions == multiline)
        #expect(MacroMultilineAgent.Builder().build().instructions == multiline)
        #expect(MacroRawStringAgent().instructions == "Raw \\n stays, \"quotes\" too.\nNext line.")
    }

    @Test("Streams via AgentRuntime signature")
    func streamSupportsSessionAndHooks() async throws {
        let agent: any AgentRuntime = MacroEchoAgent()

        var completed: AgentResult?
        for try await event in agent.stream("hello", session: nil, observer: nil) {
            if case let .lifecycle(.completed(result: result)) = event {
                completed = result
            }
        }

        #expect(completed?.output == "Echo: hello")
    }

    @Test("Generated Builder supports typed tool bridging")
    func builderSupportsTypedToolBridging() async throws {
        let agent = MacroEchoAgent.Builder()
            .addTool(EchoTypedTool())
            .build()

        #expect(agent.tools.contains { $0.name == "echo" })
    }

    @Test("Generated run seeds replay into eligible composite memory layers")
    func generatedRunSeedsReplayIntoCompositeMemoryLayer() async throws {
        let seedable = ConversationMemory(maxMessages: 20)
        let staticMemory = StaticMacroContextMemory(context: "Static context includes the garnet-anchor marker.")
        let composite = CompositeMemory([seedable, staticMemory])
        let session = InMemorySession(sessionId: "macro-composite-memory")
        try await session.addItems([
            .user("Replay history includes the prism-session marker.")
        ])

        let agent = MacroEchoAgent(memory: composite)

        _ = try await agent.run("current turn", session: session)

        let seedableContext = await seedable.context(for: "prism current", tokenLimit: 1_000)
        #expect(seedableContext.contains("prism-session marker"))
        #expect(seedableContext.contains("current turn"))
    }

    @Test("Generated run dispatches lifecycle to defaulted Memory requirements")
    func generatedRunDispatchesLifecycle() async throws {
        let memory = SessionLifecycleProbeMemory()
        let agent = MacroEchoAgent(memory: memory)

        _ = try await agent.run("lifecycle probe")

        #expect(await memory.beginCount == 1)
        #expect(await memory.endCount == 1)
    }
}

private actor StaticMacroContextMemory: Memory {
    nonisolated let allowsAutomaticSessionSeeding = false

    private let contextText: String

    init(context: String) {
        self.contextText = context
    }

    var count: Int { get async { 1 } }
    var isEmpty: Bool { get async { false } }

    func add(_ message: MemoryMessage) async {
    }

    func context(for query: String, tokenLimit: Int) async -> String {
        return contextText
    }

    func allMessages() async -> [MemoryMessage] {
        []
    }

    func clear() async {}
}
