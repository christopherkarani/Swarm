// Agent+SessionMemory.swift
// Swarm Framework
//
// Keeps a session's history and the agent's memory apart. The session owns the
// conversation: recent items go into the prompt as messages, and memory only
// receives what no longer fits there.

import Foundation

// MARK: - SessionHistoryWindow

/// The recent part of a session that goes into the prompt as messages.
struct SessionHistoryWindow: Sendable {
    static let empty = SessionHistoryWindow(messages: [], olderCount: 0)

    /// Recent items, starting at a user message whenever the session has one.
    let messages: [MemoryMessage]

    /// How many items in the session are older than ``messages``.
    let olderCount: Int

    /// Loads the newest items, up to `limit`.
    ///
    /// A window that opened in the middle of a turn would show the model a tool
    /// result without the call it answers, so the start moves forward to the
    /// next user message. When the newest turn alone is longer than `limit`,
    /// the start moves back to that turn's user message instead.
    static func load(from session: any Session, limit: Int?) async throws -> SessionHistoryWindow {
        guard let limit else {
            return SessionHistoryWindow(messages: try await session.getAllItems(), olderCount: 0)
        }

        let total = try await session.getItemCount()
        guard limit > 0, total > 0 else {
            return SessionHistoryWindow(messages: [], olderCount: total)
        }

        let recent = try await session.getItems(limit: limit)
        guard recent.count < total else {
            return SessionHistoryWindow(messages: recent, olderCount: 0)
        }

        if let start = recent.firstIndex(where: { $0.role == .user }) {
            let messages = Array(recent[start...])
            return SessionHistoryWindow(messages: messages, olderCount: total - messages.count)
        }

        let all = try await session.getAllItems()
        guard let start = all.lastIndex(where: { $0.role == .user }) else {
            return SessionHistoryWindow(messages: recent, olderCount: total - recent.count)
        }
        return SessionHistoryWindow(messages: Array(all[start...]), olderCount: start)
    }
}

// MARK: - Attaching memory to a run

extension Agent {
    /// The memory one run may read and write, and the tracker slot it holds.
    struct AttachedRunMemory {
        let dependencies: AgentTurnDependencies

        /// Set while this run holds a session-isolated memory layer. Pass it to
        /// ``DefaultMemorySessionTracker/endRun(for:)`` when the run ends.
        let trackedMemoryKey: ObjectIdentifier?
    }

    /// Decides which memory a run uses, so that text from one session never
    /// reaches another.
    ///
    /// - With a session, the agent's default memory holds only items that are
    ///   too old for the prompt window, and it is left out until there are some.
    /// - A layer that a memory names in ``Memory/trackedSessionMemory`` is
    ///   cleared when the session changes, then receives the older items. A run
    ///   without a session clears it too, or leaves the memory out while a
    ///   session run is using that layer.
    /// - Any other memory belongs to the app. Swarm copies older items into it
    ///   only when it starts out empty, and then only for that one session.
    ///   Other runs leave it out rather than read that text.
    func attachMemory(
        _ dependencies: AgentTurnDependencies,
        session: (any Session)?,
        window: SessionHistoryWindow
    ) async throws -> AttachedRunMemory {
        guard let memory = dependencies.memory else {
            return AttachedRunMemory(dependencies: dependencies, trackedMemoryKey: nil)
        }

        let tracker = runEnvironment.defaultMemorySessionTracker
        let usesDefaultMemory = dependencies.memorySource == .fallbackDefault

        guard let session else {
            // Session text sits in the tracked layer when a memory has one. The
            // default memory is its own tracked layer.
            guard let trackedMemory = dependencies.trackedSessionMemory else {
                let holdsSessionText = await tracker.sessionCopied(into: memory) != nil
                return AttachedRunMemory(
                    dependencies: holdsSessionText ? dependencies.withoutMemory() : dependencies,
                    trackedMemoryKey: nil
                )
            }
            switch await tracker.claimWithoutSession(memoryObjectIdentifier(trackedMemory)) {
            case .ready:
                return AttachedRunMemory(dependencies: dependencies, trackedMemoryKey: nil)
            case .holdsSessionText:
                await trackedMemory.clear()
                return AttachedRunMemory(dependencies: dependencies, trackedMemoryKey: nil)
            case .inUseBySession:
                return AttachedRunMemory(dependencies: dependencies.withoutMemory(), trackedMemoryKey: nil)
            }
        }

        if usesDefaultMemory, window.olderCount == 0 {
            return AttachedRunMemory(dependencies: dependencies.withoutMemory(), trackedMemoryKey: nil)
        }

        if let trackedMemory = dependencies.trackedSessionMemory {
            let key = memoryObjectIdentifier(trackedMemory)
            if try await tracker.beginRun(for: key, sessionID: session.sessionId) {
                await trackedMemory.clear()
            }
            do {
                try await copyOlderItems(from: session, window: window, into: trackedMemory, clearsStaleCopy: true)
            } catch {
                await tracker.endRun(for: key)
                throw error
            }
            return AttachedRunMemory(dependencies: dependencies, trackedMemoryKey: key)
        }

        switch await tracker.sessionCopied(into: memory) {
        case session.sessionId:
            try await copyOlderItems(from: session, window: window, into: memory, clearsStaleCopy: false)
        case .some:
            Log.memory.info(
                "This agent's memory holds older turns of another session, so this run doesn't use it. Give each conversation its own agent or memory to use both."
            )
            return AttachedRunMemory(dependencies: dependencies.withoutMemory(), trackedMemoryKey: nil)
        case nil:
            if window.olderCount > 0,
               !memory.recordsConversationTurns,
               memory.allowsAutomaticSessionSeeding,
               await memory.shouldImportSessionHistory(),
               await tracker.claim(memory, sessionID: session.sessionId)
            {
                try await copyOlderItems(from: session, window: window, into: memory, clearsStaleCopy: false)
            }
        }
        return AttachedRunMemory(dependencies: dependencies, trackedMemoryKey: nil)
    }

    /// Copies the session items that are older than the prompt window and that
    /// `memory` hasn't received yet.
    private func copyOlderItems(
        from session: any Session,
        window: SessionHistoryWindow,
        into memory: any Memory,
        clearsStaleCopy: Bool
    ) async throws {
        guard memory.allowsAutomaticSessionSeeding else { return }

        let tracker = runEnvironment.defaultMemorySessionTracker
        let key = memoryObjectIdentifier(memory)
        var copied = await tracker.copiedItemCount(for: key)
        if copied > window.olderCount {
            // The session was cleared or shortened after the copy was made.
            guard clearsStaleCopy else { return }
            await memory.clear()
            copied = 0
        }

        if window.olderCount > copied {
            let missing = window.olderCount - copied
            let items = try await session.getItems(limit: missing + window.messages.count)
            await memory.importSessionHistory(Array(items.prefix(missing)))
        }
        await tracker.setCopiedItemCount(window.olderCount, for: key)
    }

    // MARK: - Turns that stop early

    /// Stores what happened in a turn that failed after a tool ran.
    ///
    /// Tools can send, buy or delete things. Without a record, the next turn
    /// would not know about it and could do the same thing again. Nothing is
    /// stored for a turn that failed before any tool ran, or inside a durable
    /// workflow, where the step runs again from its journal.
    func recordInterruptedTurn(
        userMessage: MemoryMessage,
        transcriptMessages: [MemoryMessage],
        resultBuilder: AgentResult.Builder,
        session: (any Session)?,
        dependencies: AgentTurnDependencies
    ) async {
        guard WorkflowDurableApprovalGate.ledger == nil else { return }

        let items = InterruptedTurn.items(
            userMessage: userMessage,
            transcriptMessages: transcriptMessages,
            invocations: resultBuilder.completedToolInvocations(),
            unfinishedCalls: resultBuilder.unfinishedToolCalls()
        )
        guard !items.isEmpty else { return }

        if let session {
            // The run may have been cancelled, and the record still has to be written.
            let write = Task { try await session.addItems(items) }
            do {
                try await write.value
            } catch {
                Log.agents.error("Couldn't store the interrupted turn in the session: \(error.localizedDescription)")
            }
        }
        await recordTurnInMemory(items, session: session, dependencies: dependencies)
    }
}

// MARK: - InterruptedTurn

/// Builds a replayable transcript for a turn that failed after a tool ran.
enum InterruptedTurn {
    static let closingText = "(This reply stopped before it was finished.)"
    static let missingResultText = "No result. The run stopped before this tool call finished, so it may or may not have taken effect."

    static func items(
        userMessage: MemoryMessage,
        transcriptMessages: [MemoryMessage],
        invocations: [ToolInvocation],
        unfinishedCalls: [ToolCall]
    ) -> [MemoryMessage] {
        guard !invocations.isEmpty || !unfinishedCalls.isEmpty else { return [] }

        var items = [userMessage]
        let transcript = SwarmTranscript(memoryMessages: transcriptMessages)
        if transcript.entries.contains(where: { !$0.toolCalls.isEmpty }) {
            items += completed(transcriptMessages, entries: transcript.entries, invocations: invocations)
        } else {
            // The provider ran the tools itself, so only the run's records have them.
            items += transcriptMessages
            items += recorded(invocations: invocations, unfinishedCalls: unfinishedCalls)
        }

        if items.last?.role != .assistant {
            items.append(SwarmTranscriptCodec.encodeMessage(role: .assistant, content: closingText))
        }
        return items
    }

    /// Adds a result for every call of the last batch that has none.
    private static func completed(
        _ messages: [MemoryMessage],
        entries: [SwarmTranscriptEntry],
        invocations: [ToolInvocation]
    ) -> [MemoryMessage] {
        guard let lastBatch = entries.lastIndex(where: { !$0.toolCalls.isEmpty }) else {
            return messages
        }

        var unanswered = entries[lastBatch].toolCalls
        for answer in entries[(lastBatch + 1)...] where answer.role == .tool {
            if let index = unanswered.firstIndex(where: { call in
                answer.toolCallID.map { $0 == call.id } ?? (answer.toolName == call.name)
            }) {
                unanswered.remove(at: index)
            }
        }

        return messages + unanswered.map { call in
            let invocation = invocations.last { invocation in
                call.id.map { $0 == invocation.call.providerCallId } ?? (invocation.call.toolName == call.name)
            }
            return SwarmTranscriptCodec.encodeMessage(
                role: .tool,
                content: invocation.map(resultText) ?? missingResultText,
                toolName: call.name,
                toolCallID: call.id
            )
        }
    }

    private static func recorded(
        invocations: [ToolInvocation],
        unfinishedCalls: [ToolCall]
    ) -> [MemoryMessage] {
        let calls = invocations.map { ($0.call, resultText($0)) } + unfinishedCalls.map { ($0, missingResultText) }
        return calls.flatMap { call, result in
            let id = call.providerCallId ?? call.id.uuidString
            return [
                SwarmTranscriptCodec.encodeMessage(
                    role: .assistant,
                    content: "",
                    toolCalls: [
                        InferenceResponse.ParsedToolCall(id: id, name: call.toolName, arguments: call.arguments)
                    ]
                ),
                SwarmTranscriptCodec.encodeMessage(
                    role: .tool,
                    content: result,
                    toolName: call.toolName,
                    toolCallID: id
                ),
            ]
        }
    }

    private static func resultText(_ invocation: ToolInvocation) -> String {
        switch invocation.result.outcome {
        case let .success(output):
            Agent.toolOutputText(for: output)
        case let .failure(message):
            AgentTurnKernel.toolFailureConversationText(message: message)
        }
    }
}
