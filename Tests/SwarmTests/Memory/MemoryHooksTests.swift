import Foundation
@testable import Swarm
import Testing

@Suite("Memory Hooks")
struct MemoryHooksTests {
    @Test("Memory without capability implementations resolves defaulted hooks")
    func memoryWithoutCapabilitiesResolvesDefaultedHooks() async throws {
        let memory = ConversationMemory()
        let hooks = MemoryHooks.resolved(from: memory)

        // Capability closures always wrap witnesses, defaulted ones included.
        let begin = try #require(hooks.beginMemorySession)
        let end = try #require(hooks.endMemorySession)
        await begin()
        await end()

        let contextForQuery = try #require(hooks.contextForQuery)
        let context = await contextForQuery(
            MemoryQuery(text: "query", tokenLimit: 10, maxItems: 1, maxItemTokens: 10)
        )
        #expect(context == "")

        // Prompt metadata defaults to nil for memories without descriptor data.
        #expect(hooks.memoryPromptTitle == nil)
        #expect(hooks.memoryPromptGuidance == nil)
        #expect(hooks.memoryPriority == nil)
        #expect(hooks.trackedSessionMemory == nil)
        #expect(hooks.allowsAutomaticSessionSeeding)

        // Default seed gate mirrors isEmpty; default replay appends via add(_:).
        let shouldImport = try #require(hooks.shouldImportSessionHistory)
        #expect(await shouldImport())

        let importHistory = try #require(hooks.importSessionHistory)
        await importHistory([.user("seeded")])
        #expect(await memory.count == 1)
    }

    @Test("Default and composite tracked session identity use ObjectIdentifier")
    func defaultVersusCompositeTrackedSessionIdentity() throws {
        let defaultMemory = ConversationMemory()
        let defaultTracked = try #require(
            resolvedTrackedSessionMemory(from: defaultMemory, defaultMemory: defaultMemory)
        )
        #expect(memoriesAreSameInstance(defaultMemory, defaultTracked))
        #expect(resolvedTrackedSessionMemory(from: ConversationMemory(), defaultMemory: defaultMemory) == nil)

        let tracked = ConversationMemory()
        let staticLayer = ConversationMemory()
        let composite = CompositeMemory([staticLayer, tracked], trackedSessionMemory: tracked)
        let resolvedTracked = try #require(
            resolvedTrackedSessionMemory(from: composite, defaultMemory: nil)
        )

        #expect(memoriesAreSameInstance(resolvedTracked, tracked))
        #expect(!memoriesAreSameInstance(resolvedTracked, composite))
        #expect(memoryObjectIdentifier(composite) != memoryObjectIdentifier(tracked))
        #expect(
            MemoryHooks.resolved(from: composite).trackedSessionMemory.map(memoryObjectIdentifier)
                == memoryObjectIdentifier(tracked)
        )
    }
}
