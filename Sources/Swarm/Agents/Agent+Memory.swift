// Agent+Memory.swift
// Swarm Framework
//
// Extracted from Agent.swift. Effects stay on Agent behind AgentTurnKernel;
// collaborators come from the once-per-turn AgentTurnDependencies snapshot.

import Foundation

extension Agent {
    /// Adds a finished turn to memory when that memory keeps the conversation.
    ///
    /// The session is the record of a conversation, so memory only gets the turn
    /// when it asks for it (``Memory/recordsConversationTurns``) or when the run
    /// has no session and uses the agent's default memory. Tool results are left
    /// out because the turn already added them as they arrived.
    func recordTurnInMemory(
        _ items: [MemoryMessage],
        session: (any Session)?,
        dependencies: AgentTurnDependencies
    ) async {
        guard let memory = dependencies.memory else { return }

        if !memory.recordsConversationTurns {
            guard session == nil, dependencies.shouldPersistNoSessionTurnToDefaultMemory else { return }
            let key = memoryObjectIdentifier(memory)
            // A session run may have taken over the default memory meanwhile.
            guard await runEnvironment.defaultMemorySessionTracker.belongsToSession(key) == false else { return }
        }

        for message in items where message.role == .user || message.role == .assistant {
            await memory.add(message)
        }
    }

    /// Creates the package default memory for agents that do not pass one explicitly.
    ///
    /// The default memory lives in the process and belongs to one agent. With the
    /// Integrations trait it is a ``ContextCoreMemory``, otherwise a
    /// ``SlidingWindowMemory``. Nothing is written to disk.
    ///
    /// Prefer this over constructing integration types from macros or client code so
    /// trait gating stays inside the Swarm module.
    /// - Parameter waxStoreURL: Pass a location to get a ``DefaultAgentMemory``
    ///   that stores every turn there and recalls it after a restart. Ignored
    ///   without the Integrations trait.
    public static func makeDefaultMemory(waxStoreURL: URL? = nil) throws -> any Memory {
        #if SWARM_INTEGRATIONS && canImport(ContextCore)
        guard let waxStoreURL else {
            return try ContextCoreMemory()
        }
        return try DefaultAgentMemory(configuration: DefaultAgentMemory.Configuration(waxStoreURL: waxStoreURL))
        #else
        // Lean builds (Integrations off). ContextCore links on all platforms
        // when Integrations is on, so this branch is trait-only, not platform-gated.
        return SlidingWindowMemory()
        #endif
    }
}
