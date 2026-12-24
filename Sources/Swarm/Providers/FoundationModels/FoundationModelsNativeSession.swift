// FoundationModelsNativeSession.swift
// Swarm Framework
//
// Persistent LanguageModelSession store, native respond/stream, transcript mapping.

import Foundation

#if canImport(FoundationModels)
import FoundationModels

/// Identity for a reused native Foundation Models session.
@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@available(tvOS, unavailable)
@available(watchOS, unavailable)
struct FoundationModelsNativeSessionIdentity: Hashable, Sendable {
    var conversationID: String
    var instructions: String
    var toolNames: [String]
}

/// Result of one native-session turn after Apple's tool loop completes.
@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@available(tvOS, unavailable)
@available(watchOS, unavailable)
struct FoundationModelsNativeTurnResult: Sendable {
    let content: String
    let transcriptMessages: [InferenceMessage]
    let usage: TokenUsage?
}

/// Holds a `LanguageModelSession` so native mode can reuse Apple's transcript
/// across Swarm turns of the same conversation.
///
/// ## Lifecycle
///
/// Within one `Agent.run`, Apple's `respond`/`streamResponse` owns the inner
/// tool loop on a single session (parallel tool calls + KV for that turn).
/// Across `Agent.run` calls with the same tools, instructions, and conversation
/// id, a **new** session is created that copies the previous ``Transcript`` so
/// history is preserved while tool wrappers bind to the current run's observers.
/// The previous session object's on-device KV cache is not kept — Apple does
/// not expose a way to retarget tools on a live session.
///
/// The session is discarded when:
/// - tools or instructions change (identity mismatch) on a **free** slot
/// - the conversation id changes on a **free** slot
/// - `discard(_:)` is called for the lease that currently owns the slot
/// - this store is deallocated with the provider instance
///
/// Re-entry while an owned loop is active, or while the stored session is
/// still `isResponding`, returns a **detached** session from `create()` and
/// leaves the stored slot untouched. Nested `.nativeSession` AgentTool runs
/// and a second `Agent.run` on a shared provider therefore cannot clobber
/// the parent. `discard` of a detached or already-ended lease is a no-op.
///
/// Memory is injected only when a **new** transcript is started (the first
/// prompt carries Swarm history). Subsequent turns send only the latest user
/// message.
@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@available(tvOS, unavailable)
@available(watchOS, unavailable)
actor FoundationModelsNativeSessionStore {
    private var session: LanguageModelSession?
    private var identity: FoundationModelsNativeSessionIdentity?
    private var nextGeneration: UInt64 = 0
    private var activeOwnedLoop: UInt64?

    /// Token for one `tryBeginOwnedLoop` acquisition.
    ///
    /// A zero generation is detached (nested / in-flight): `endOwnedLoop` and
    /// `discard` ignore it. Owned generations only mutate the slot while they
    /// are still the active lease.
    struct Lease: Sendable, Equatable {
        fileprivate let generation: UInt64

        var isOwned: Bool { generation != 0 }

        static let detached = Lease(generation: 0)
    }

    /// Acquires a session for one provider-owned tool loop.
    ///
    /// - Returns: An owned session (stored, `lease.isOwned == true`) when the
    ///   slot is free; otherwise a throwaway session that does not replace
    ///   whatever is already stored.
    func tryBeginOwnedLoop(
        matching identity: FoundationModelsNativeSessionIdentity,
        create: @Sendable () -> LanguageModelSession,
        recreate: @Sendable (Transcript) -> LanguageModelSession
    ) -> (session: LanguageModelSession, reusedTranscript: Bool, lease: Lease) {
        if isSlotBusy {
            return (create(), false, .detached)
        }

        let created: LanguageModelSession
        let reused: Bool
        if self.identity == identity, let current = session {
            created = recreate(current.transcript)
            reused = true
        } else {
            created = create()
            reused = false
        }
        session = created
        self.identity = identity
        nextGeneration += 1
        let generation = nextGeneration
        activeOwnedLoop = generation
        return (created, reused, Lease(generation: generation))
    }

    /// Releases the owned-loop flag after a successful turn. The session stays
    /// stored for the next same-identity `Agent.run`.
    func endOwnedLoop(_ lease: Lease) {
        guard lease.generation != 0, activeOwnedLoop == lease.generation else { return }
        activeOwnedLoop = nil
    }

    /// Nils the stored session only when `lease` still owns the slot.
    func discard(_ lease: Lease) {
        guard lease.generation != 0, activeOwnedLoop == lease.generation else { return }
        session = nil
        identity = nil
        activeOwnedLoop = nil
    }

    func isStored(_ candidate: LanguageModelSession) -> Bool {
        session === candidate
    }

    func hasStoredSession() -> Bool {
        session != nil
    }

    func isOwnedLoopActive() -> Bool {
        activeOwnedLoop != nil
    }

    private var isSlotBusy: Bool {
        activeOwnedLoop != nil || session?.isResponding == true
    }
}

/// Maps Apple `Transcript` entries produced during a native turn into Swarm
/// ``MemoryMessage`` values for conversation persistence.
@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@available(tvOS, unavailable)
@available(watchOS, unavailable)
enum FoundationModelsNativeTranscriptMapper {
    /// Converts new transcript entries (after a turn) into Swarm memory messages.
    ///
    /// User prompts are omitted — ``Agent`` already stores the user turn.
    /// Instructions are omitted — they are session configuration, not history.
    static func turnTranscriptMessages<S: Sequence>(
        from entries: S
    ) -> [InferenceMessage] where S.Element == Transcript.Entry {
        var messages: [InferenceMessage] = []
        for entry in entries {
            switch entry {
            case .instructions, .prompt:
                continue
            case let .toolCalls(calls):
                let parsed = calls.map { call in
                    InferenceMessage.ToolCall(
                        id: call.id,
                        name: call.toolName,
                        arguments: FoundationModelsSchemaConversion.argumentDictionary(from: call.arguments)
                    )
                }
                messages.append(.assistant("", toolCalls: parsed))
            case let .toolOutput(output):
                messages.append(
                    .tool(
                        name: output.toolName,
                        content: concatenatedText(output.segments),
                        toolCallID: output.id
                    )
                )
            case let .response(response):
                let text = concatenatedText(response.segments)
                guard !text.isEmpty else { continue }
                messages.append(.assistant(text))
            case .reasoning:
                // The model's private reasoning is not part of the conversation.
                continue
            @unknown default:
                continue
            }
        }
        return messages
    }

    static func concatenatedText(_ segments: [Transcript.Segment]) -> String {
        segments.map { segment in
            switch segment {
            case let .text(text):
                return text.content
            case let .structure(structure):
                return structure.content.jsonString
            case .attachment:
                // An image has no text form.
                return ""
            @unknown default:
                return ""
            }
        }.joined()
    }
}

@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@available(tvOS, unavailable)
@available(watchOS, unavailable)
extension FoundationModelsInferenceProvider {
    /// Tool schemas bound onto a native `LanguageModelSession` after profile resolution.
    ///
    /// Matches capture-mode ``generateWithToolCalls``: `resolveTurn` first, then
    /// drop every tool when the resolved `toolChoice` is ``ToolChoice/none``.
    func nativeExecutingToolSchemas(
        messages: [InferenceMessage],
        tools: [ToolSchema],
        options: InferenceOptions
    ) -> [ToolSchema] {
        let resolved = resolveTurn(messages: messages, tools: tools, options: options)
        return Self.executingToolSchemas(
            resolvedTools: resolved.tools,
            toolChoice: resolved.options.toolChoice
        )
    }

    /// Selects executing schemas from an already-resolved turn.
    static func executingToolSchemas(
        resolvedTools: [ToolSchema],
        toolChoice: ToolChoice?
    ) -> [ToolSchema] {
        toolChoice == ToolChoice.none ? [] : resolvedTools
    }

    /// Runs a provider-owned tool loop using the call's ``ToolCallExecutor``.
    ///
    /// - Throws: ``AgentError/inferenceProviderUnavailable(reason:)`` with Apple's
    ///   reason when the model is unavailable. Owned-loop adapters do not fall
    ///   back to capture.
    func completeProviderOwnedToolLoop(
        messages: [InferenceMessage],
        tools: [ToolSchema],
        options: InferenceOptions,
        toolExecutor: ToolCallExecutor
    ) async throws -> InferenceResponse {
        try requireAvailableModel()

        // Resolve before bridging so DynamicAgentProfile toolFilter / toolChoice.none
        // bind onto LanguageModelSession (same order as capture-mode generateWithToolCalls).
        let requestedTools = nativeExecutingToolSchemas(
            messages: messages,
            tools: tools,
            options: options
        )
        let executingTools: [any FoundationModels.Tool]
        if requestedTools.isEmpty {
            executingTools = []
        } else {
            do {
                executingTools = try FoundationModelsToolBridge.makeExecutingTools(
                    from: requestedTools,
                    executor: toolExecutor
                )
            } catch {
                throw AgentError.generationFailed(
                    reason: "Failed to bridge Swarm tools to FoundationModels.Tool: \(error)"
                )
            }
        }

        let native = try await respondUsingNativeSession(
            messages: messages,
            tools: executingTools,
            toolSchemas: requestedTools,
            options: options,
            conversationID: options.conversationId ?? "foundation-models-owned-loop",
            onOutputChunk: nil
        )
        return InferenceResponse(
            content: native.content,
            toolCalls: [],
            finishReason: .completed,
            usage: native.usage,
            transcriptMessages: native.transcriptMessages
        )
    }

    /// Runs one native-session turn: Apple owns the tool loop; Swarm consumes the
    /// final response and maps new transcript entries into memory messages.
    ///
    /// - Parameters:
    ///   - messages: Swarm conversation history. On a **new** session this is
    ///     flattened into the first prompt (memory injection at session start).
    ///     On a **reused** session only the latest user message is sent.
    ///   - tools: Executing `FoundationModels.Tool` values (Task 2 wrappers).
    ///   - options: Generation options. On OS 27, `toolChoice` maps to
    ///     the profile's `toolCallingMode`, and ``ToolChoice/required`` forces
    ///     only the first tool call. On OS 26 it is still prompt text.
    ///   - conversationID: Session key. Changing it discards the native session.
    ///   - onOutputChunk: When non-nil, uses `streamResponse` and reports text
    ///     deltas. Tool-call partials are not streamed — Apple executes tools
    ///     inside the session before yielding the final answer tokens.
    ///
    /// Cancellation is cooperative via `Task.checkCancellation` around the FM
    /// call. Timeout is enforced by the caller (``Agent`` wraps this in its
    /// remaining-timeout helper). Foundation Models has no native timeout API.
    /// ``AgentConfiguration/maxIterations`` is **not** applied inside Apple's loop.
    func respondUsingNativeSession(
        messages: [InferenceMessage],
        tools: [any FoundationModels.Tool],
        toolSchemas: [ToolSchema] = [],
        options: InferenceOptions,
        conversationID: String,
        onOutputChunk: (@Sendable (String) async -> Void)? = nil
    ) async throws -> FoundationModelsNativeTurnResult {
        let resolved = resolveTurn(messages: messages, tools: toolSchemas, options: options)
        let boundSchemas = Self.executingToolSchemas(
            resolvedTools: resolved.tools,
            toolChoice: resolved.options.toolChoice
        )
        // Never bind a wider set than the resolved schemas. If the caller omitted
        // schemas, keep the executing tools unless resolved toolChoice is `.none`.
        let boundTools: [any FoundationModels.Tool]
        if resolved.options.toolChoice == ToolChoice.none {
            boundTools = []
        } else if toolSchemas.isEmpty {
            boundTools = tools
        } else {
            let boundNames = Set(boundSchemas.map(\.name))
            boundTools = tools.filter { boundNames.contains($0.name) }
        }
        let identity = FoundationModelsNativeSessionIdentity(
            conversationID: conversationID,
            instructions: resolved.instructions ?? "",
            toolNames: boundTools.map(\.name).sorted()
        )
        do {
            return try await FoundationModelsContextBudget.withOverflowRetry(
                messages: resolved.messages,
                profile: envelopeProfile(options: resolved.options, tools: boundSchemas),
                // Tools may have side effects and streamed text is already out,
                // so neither may happen twice. The failed attempt discarded its
                // session, so the second one starts from the shorter messages.
                canRetry: { onOutputChunk == nil && !FoundationModelsToolBridge.hasRunTool(in: boundTools) },
                attempt: { fitted in
                    try await runOwnedLoop(
                        messages: fitted,
                        tools: boundTools,
                        toolSchemas: boundSchemas,
                        options: resolved.options,
                        identity: identity,
                        onOutputChunk: onOutputChunk
                    )
                }
            )
        } catch {
            throw ownedLoopError(from: error)
        }
    }

    /// One attempt of ``respondUsingNativeSession(messages:tools:toolSchemas:options:conversationID:onOutputChunk:)``.
    /// Any error discards the stored session and is rethrown as it came.
    private func runOwnedLoop(
        messages: [InferenceMessage],
        tools: [any FoundationModels.Tool],
        toolSchemas: [ToolSchema],
        options: InferenceOptions,
        identity: FoundationModelsNativeSessionIdentity,
        onOutputChunk: (@Sendable (String) async -> Void)?
    ) async throws -> FoundationModelsNativeTurnResult {
        let (instructions, conversation) = DynamicProfileResolution.splitInstructions(from: messages)
        let history = FoundationModelsTranscriptSeed.resolve(
            messages: conversation,
            instructions: instructions,
            tools: toolSchemas,
            options: options
        )
        let snapshot = FoundationModelsOwnedLoopSnapshot(
            instructions: instructions,
            options: options,
            reasoning: ownedLoopReasoningLevel
        )
        let store = nativeSessionStore
        let (session, reused, lease) = await store.tryBeginOwnedLoop(matching: identity) {
            self.makeOwnedLoopSession(tools: tools, history: history, snapshot: snapshot)
        } recreate: { transcript in
            self.makeProfileSession(tools: tools, snapshot: snapshot, history: transcript)
        }

        // A reused session already holds this history, so only the pending
        // turn is sent. Otherwise the pre-resolved turn stands as-is.
        let turn = reused
            ? FoundationModelsTranscriptSeed.resolve(
                messages: conversation,
                instructions: instructions,
                tools: toolSchemas,
                options: options,
                historyResident: true
            )
            : history
        let prompt = turn.prompt
        let promptImages = turn.images

        var generationOptions = makeGenerationOptions(from: options, hasTools: !tools.isEmpty)
        if #available(macOS 27.0, iOS 27.0, visionOS 27.0, *) {
            // A mode on the request would overrule the profile, which lifts a
            // required tool call after the first one.
            generationOptions.toolCallingMode = nil
        }
        let reasoningLevel = ownedLoopReasoningLevel
        let startCount = session.transcript.count

        do {
            try Task.checkCancellation()
            let content: String
            let usage: TokenUsage?
            let multimodal = multimodalPrompt(text: prompt, images: promptImages)
            if let onOutputChunk {
                let streamed: (content: String, usage: TokenUsage?)
                if let multimodal {
                    streamed = try await streamNativeResponse(
                        session: session,
                        prompt: multimodal,
                        options: generationOptions,
                        reasoningLevel: reasoningLevel,
                        onOutputChunk: onOutputChunk
                    )
                } else {
                    streamed = try await streamNativeResponse(
                        session: session,
                        prompt: prompt,
                        options: generationOptions,
                        reasoningLevel: reasoningLevel,
                        onOutputChunk: onOutputChunk
                    )
                }
                content = applyStopSequences(streamed.content, options: options)
                usage = streamed.usage
            } else if let multimodal {
                let response = try await respondNative(
                    session: session,
                    prompt: multimodal,
                    options: generationOptions,
                    reasoningLevel: reasoningLevel
                )
                content = applyStopSequences(response.content, options: options)
                usage = response.usage
            } else {
                let response = try await respondNative(
                    session: session,
                    prompt: prompt,
                    options: generationOptions,
                    reasoningLevel: reasoningLevel
                )
                content = applyStopSequences(response.content, options: options)
                usage = response.usage
            }
            try Task.checkCancellation()
            let newEntries = session.transcript.dropFirst(startCount)
            let transcriptMessages = FoundationModelsNativeTranscriptMapper.turnTranscriptMessages(
                from: newEntries
            )
            await store.endOwnedLoop(lease)
            return FoundationModelsNativeTurnResult(
                content: content,
                transcriptMessages: transcriptMessages.isEmpty
                    ? [.assistant(content)]
                    : transcriptMessages,
                usage: usage
            )
        } catch {
            await store.discard(lease)
            throw error
        }
    }

    /// Handoff and approval requests leave the loop unchanged. Everything else
    /// becomes an ``AgentError``.
    private func ownedLoopError(from error: any Error) -> any Error {
        let cause = (error as? LanguageModelSession.ToolCallError)?.underlyingError ?? error
        switch cause {
        case is OwnedLoopHandoffRequest, is WorkflowToolApprovalRequest:
            return cause
        case is CancellationError:
            return AgentError.cancelled
        case let native as FoundationModelsNativeToolError:
            return AgentError.toolFailure(
                toolName: native.toolName,
                message: native.message,
                cause: native.cause ?? native
            )
        default:
            return mapError(error)
        }
    }

    private func respondNative(
        session: LanguageModelSession,
        prompt: String,
        options: GenerationOptions,
        reasoningLevel: FoundationModelsReasoningLevel?
    ) async throws -> (content: String, usage: TokenUsage?) {
        if #available(macOS 27.0, iOS 27.0, visionOS 27.0, *), let reasoningLevel {
            let response = try await session.respond(
                to: prompt,
                options: options,
                contextOptions: reasoningLevel.contextOptions
            )
            return (response.content, FoundationModelsUsageMapping.tokenUsage(from: response))
        }
        let response = try await session.respond(to: prompt, options: options)
        return (response.content, FoundationModelsUsageMapping.tokenUsage(from: response))
    }

    /// Multimodal variant of ``respondNative(session:prompt:options:reasoningLevel:)``.
    private func respondNative(
        session: LanguageModelSession,
        prompt: Prompt,
        options: GenerationOptions,
        reasoningLevel: FoundationModelsReasoningLevel?
    ) async throws -> (content: String, usage: TokenUsage?) {
        if #available(macOS 27.0, iOS 27.0, visionOS 27.0, *), let reasoningLevel {
            let response = try await session.respond(
                to: prompt,
                options: options,
                contextOptions: reasoningLevel.contextOptions
            )
            return (response.content, FoundationModelsUsageMapping.tokenUsage(from: response))
        }
        let response = try await session.respond(to: prompt, options: options)
        return (response.content, FoundationModelsUsageMapping.tokenUsage(from: response))
    }

    /// New owned-loop sessions prefer a text-only `Transcript` seed from the
    /// resolved Swarm profile. Tool-bearing history still flattens.
    func makeOwnedLoopSession(
        tools: [any FoundationModels.Tool],
        history: FoundationModelsTranscriptSeed.RenderedTurn,
        snapshot: FoundationModelsOwnedLoopSnapshot
    ) -> LanguageModelSession {
        if case let .rehydrate(entries, _, _) = history,
           let transcript = FoundationModelsTranscriptSeed.makeTranscript(from: entries)
        {
            return makeProfileSession(tools: tools, snapshot: snapshot, history: transcript)
        }
        return makeProfileSession(tools: tools, snapshot: snapshot, history: nil)
    }

    private func streamNativeResponse(
        session: LanguageModelSession,
        prompt: String,
        options: GenerationOptions,
        reasoningLevel: FoundationModelsReasoningLevel?,
        onOutputChunk: @Sendable (String) async -> Void
    ) async throws -> (content: String, usage: TokenUsage?) {
        var previous = ""
        var usage: TokenUsage?
        if #available(macOS 27.0, iOS 27.0, visionOS 27.0, *), let reasoningLevel {
            for try await snapshot in session.streamResponse(
                to: prompt,
                options: options,
                contextOptions: reasoningLevel.contextOptions
            ) {
                try Task.checkCancellation()
                let current = snapshot.content
                let delta: String
                if current.hasPrefix(previous) {
                    delta = String(current.dropFirst(previous.count))
                } else {
                    delta = current
                }
                previous = current
                usage = FoundationModelsUsageMapping.tokenUsage(from: snapshot)
                if !delta.isEmpty {
                    await onOutputChunk(delta)
                }
            }
            return (previous, usage)
        }
        for try await snapshot in session.streamResponse(to: prompt, options: options) {
            try Task.checkCancellation()
            let current = snapshot.content
            let delta: String
            if current.hasPrefix(previous) {
                delta = String(current.dropFirst(previous.count))
            } else {
                delta = current
            }
            previous = current
            usage = FoundationModelsUsageMapping.tokenUsage(from: snapshot)
            if !delta.isEmpty {
                await onOutputChunk(delta)
            }
        }
        return (previous, usage)
    }

    /// Multimodal variant of the text streaming helper above.
    private func streamNativeResponse(
        session: LanguageModelSession,
        prompt: Prompt,
        options: GenerationOptions,
        reasoningLevel: FoundationModelsReasoningLevel?,
        onOutputChunk: @Sendable (String) async -> Void
    ) async throws -> (content: String, usage: TokenUsage?) {
        var previous = ""
        var usage: TokenUsage?
        if #available(macOS 27.0, iOS 27.0, visionOS 27.0, *), let reasoningLevel {
            for try await snapshot in session.streamResponse(
                to: prompt,
                options: options,
                contextOptions: reasoningLevel.contextOptions
            ) {
                try Task.checkCancellation()
                let current = snapshot.content
                let delta: String
                if current.hasPrefix(previous) {
                    delta = String(current.dropFirst(previous.count))
                } else {
                    delta = current
                }
                previous = current
                usage = FoundationModelsUsageMapping.tokenUsage(from: snapshot)
                if !delta.isEmpty {
                    await onOutputChunk(delta)
                }
            }
            return (previous, usage)
        }
        for try await snapshot in session.streamResponse(to: prompt, options: options) {
            try Task.checkCancellation()
            let current = snapshot.content
            let delta: String
            if current.hasPrefix(previous) {
                delta = String(current.dropFirst(previous.count))
            } else {
                delta = current
            }
            previous = current
            usage = FoundationModelsUsageMapping.tokenUsage(from: snapshot)
            if !delta.isEmpty {
                await onOutputChunk(delta)
            }
        }
        return (previous, usage)
    }
}
#endif
