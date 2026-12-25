// MemoryFactoryV3Tests.swift
// SwarmTests
//
// Tests for Memory protocol factory extensions (V3 dot-syntax API).
// These factories allow: agent.withMemory(.conversation()), .slidingWindow(), etc.

import Testing
@testable import Swarm

// MARK: - Memory Factory V3 Tests

@Suite("Memory Factory Extensions (V3)")
struct MemoryFactoryV3Tests {

    // MARK: - ConversationMemory Factory

    @Test(".conversation() creates a ConversationMemory")
    func conversationFactory() async {
        let memory: ConversationMemory = .conversation()
        let count = await memory.count
        #expect(count == 0)
        #expect(await memory.isEmpty)
    }

    @Test(".conversation(maxMessages:) respects the cap")
    func conversationFactoryMaxMessages() async {
        let memory: ConversationMemory = .conversation(maxMessages: 5)
        #expect(await memory.maxMessages == 5)
    }

    @Test(".conversation() default maxMessages is 100")
    func conversationFactoryDefaultMaxMessages() async {
        let memory: ConversationMemory = .conversation()
        #expect(await memory.maxMessages == 100)
    }

    // MARK: - SlidingWindowMemory Factory

    @Test(".slidingWindow() creates a SlidingWindowMemory")
    func slidingWindowFactory() async {
        let memory: SlidingWindowMemory = .slidingWindow()
        let count = await memory.count
        #expect(count == 0)
        #expect(await memory.isEmpty)
    }

    @Test(".slidingWindow(maxTokens:) respects the limit")
    func slidingWindowFactoryMaxTokens() async {
        let memory: SlidingWindowMemory = .slidingWindow(maxTokens: 2000)
        #expect(await memory.maxTokens == 2000)
    }

    @Test(".slidingWindow() default maxTokens is 4000")
    func slidingWindowFactoryDefaultMaxTokens() async {
        let memory: SlidingWindowMemory = .slidingWindow()
        #expect(await memory.maxTokens == 4000)
    }

    // MARK: - PersistentMemory Factory

    @Test(".persistent(backend:) creates a PersistentMemory with InMemoryBackend")
    func persistentFactory() async {
        let memory: PersistentMemory = .persistent(backend: InMemoryBackend())
        let count = await memory.count
        #expect(count == 0)
        #expect(await memory.isEmpty)
    }

    // MARK: - HybridMemory Factory

    @Test(".hybrid() creates a HybridMemory with default config")
    func hybridFactory() async {
        let memory: HybridMemory = .hybrid()
        let count = await memory.count
        #expect(count == 0)
        #expect(await memory.isEmpty)
    }

    @Test(".hybrid(configuration:) uses provided config")
    func hybridFactoryWithConfiguration() async {
        let config = HybridMemory.Configuration(
            shortTermMaxMessages: 15,
            longTermSummaryTokens: 500,
            summaryTokenRatio: 0.2,
            summarizationThreshold: 30
        )
        let memory: HybridMemory = .hybrid(configuration: config)
        #expect(await memory.configuration.shortTermMaxMessages == 15)
    }

    // MARK: - SummaryMemory Factory

    @Test(".summary() creates a SummaryMemory with default config")
    func summaryFactory() async {
        let memory: SummaryMemory = .summary()
        let count = await memory.count
        #expect(count == 0)
        #expect(await memory.isEmpty)
    }

    @Test(".summary(configuration:) uses provided config")
    func summaryFactoryWithConfiguration() async {
        let config = SummaryMemory.Configuration(
            recentMessageCount: 10,
            summarizationThreshold: 25,
            summaryTokenTarget: 300
        )
        let memory: SummaryMemory = .summary(configuration: config)
        #expect(await memory.configuration.recentMessageCount == 10)
    }

    // MARK: - VectorMemory Factory

    @Test(".vector(embeddingProvider:) creates a VectorMemory")
    func vectorFactory() async {
        let provider = MockEmbeddingProvider()
        let memory: VectorMemory = .vector(embeddingProvider: provider)
        let count = await memory.count
        #expect(count == 0)
        #expect(await memory.isEmpty)
    }

    @Test(".vector(embeddingProvider:similarityThreshold:) respects threshold")
    func vectorFactoryWithThreshold() async {
        let provider = MockEmbeddingProvider()
        let memory: VectorMemory = .vector(embeddingProvider: provider, similarityThreshold: 0.85)
        #expect(await memory.similarityThreshold == 0.85)
    }

    @Test(".vector(embeddingProvider:maxResults:) respects maxResults")
    func vectorFactoryWithMaxResults() async {
        let provider = MockEmbeddingProvider()
        let memory: VectorMemory = .vector(embeddingProvider: provider, maxResults: 5)
        #expect(await memory.maxResults == 5)
    }

    // MARK: - Dot-Syntax in Agent Modifier

    @Test("dot-syntax .slidingWindow() works in withMemory modifier")
    func dotSyntaxSlidingWindowInAgentModifier() throws {
        let agent = try Agent("test agent")
            .withMemory(.slidingWindow(maxTokens: 2000))
        #expect(agent.memory != nil)
    }

    @Test("dot-syntax .persistent(backend:) works in withMemory modifier")
    func dotSyntaxPersistentInAgentModifier() throws {
        let agent = try Agent("test agent")
            .withMemory(.persistent(backend: InMemoryBackend()))
        #expect(agent.memory != nil)
    }

    @Test("dot-syntax .hybrid() works in withMemory modifier")
    func dotSyntaxHybridInAgentModifier() throws {
        let agent = try Agent("test agent")
            .withMemory(.hybrid())
        #expect(agent.memory != nil)
    }

    @Test("dot-syntax .summary() works in withMemory modifier")
    func dotSyntaxSummaryInAgentModifier() throws {
        let agent = try Agent("test agent")
            .withMemory(.summary())
        #expect(agent.memory != nil)
    }
}
