// Agent+RunLoop.swift
// Swarm Framework
//
// Extracted from Agent.swift. Effects stay on Agent behind AgentTurnKernel;
// collaborators come from the once-per-turn AgentTurnDependencies snapshot.

import Foundation

extension Agent {
    /// Executes the agent with the given input and returns a result.
    /// - Parameters:
    ///   - input: The user's input/query.
    ///   - session: Optional session for conversation history management.
    ///   - observer: Optional run observer for observing agent execution events.
    /// - Returns: The result of the agent's execution.
    /// - Throws: `AgentError` if execution fails, or `GuardrailError` if guardrails trigger.
    public func run(_ input: String, session: (any Session)? = nil, observer: (any AgentObserver)? = nil) async throws -> AgentResult {
        try await run(input, attachments: [], session: session, observer: observer)
    }

    /// Executes the agent with the given input and images or audio.
    ///
    /// The model gets the attachments with the input, for this run only. A
    /// session keeps the text of the input, not the attachments.
    ///
    /// - Parameters:
    ///   - input: The user's input/query. It can't be empty.
    ///   - attachments: Images or audio that belong to the input.
    ///   - session: Optional session for conversation history management.
    ///   - observer: Optional run observer for observing agent execution events.
    /// - Returns: The result of the agent's execution.
    /// - Throws: ``AgentError/invalidInput(reason:)`` if the provider can't read
    ///   one of the attachments, and the errors of ``run(_:session:observer:)``.
    public func run(
        _ input: String,
        attachments: [InferenceMessage.Attachment],
        session: (any Session)? = nil,
        observer: (any AgentObserver)? = nil
    ) async throws -> AgentResult {
        let runID = UUID()
        await activeRuns.reserve(runID)
        let task = Task { [self] in
            try await runInternal(
                input,
                attachments: attachments,
                session: session,
                observer: observer,
                structuredOutputRequest: nil
            )
        }
        await activeRuns.attach(runID) { [task] in
            task.cancel()
        }

        do {
            let result = try await withTaskCancellationHandler(
                operation: {
                    try await task.value.agentResult
                },
                onCancel: {
                    task.cancel()
                }
            )
            await activeRuns.finish(runID)
            return result
        } catch {
            task.cancel()
            await activeRuns.finish(runID)
            throw normalizeCancellation(error)
        }
    }

    /// Executes the agent and enforces a structured output contract for the final assistant response.
    ///
    /// When ``StructuredOutputRequest/required`` is `false`, JSON parse failure
    /// does not throw: ``StructuredOutputResult/value`` is `.null` and
    /// ``StructuredOutputResult/rawJSON`` is the assistant text.
    public func runStructured(
        _ input: String,
        request: StructuredOutputRequest,
        session: (any Session)? = nil,
        observer: (any AgentObserver)? = nil
    ) async throws -> StructuredAgentResult {
        let runID = UUID()
        await activeRuns.reserve(runID)
        let task = Task { [self] in
            try await runInternal(input, session: session, observer: observer, structuredOutputRequest: request)
        }
        await activeRuns.attach(runID) { [task] in
            task.cancel()
        }

        do {
            let result = try await withTaskCancellationHandler(
                operation: {
                    try await task.value
                },
                onCancel: {
                    task.cancel()
                }
            )
            await activeRuns.finish(runID)

            guard let structuredOutput = result.structuredOutput else {
                throw AgentError.generationFailed(reason: "Structured output request completed without a structured result")
            }

            return StructuredAgentResult(agentResult: result.agentResult, structuredOutput: structuredOutput)
        } catch {
            task.cancel()
            await activeRuns.finish(runID)
            throw normalizeCancellation(error)
        }
    }

    /// Executes the agent and decodes the structured output as `Output`.
    ///
    /// Swarm decodes ``StructuredOutputResult/rawJSON`` once. Invalid JSON for
    /// `Output` throws ``AgentError/structuredOutputDecodingFailed(reason:underlying:)``.
    /// The non-generic ``runStructured(_:request:session:observer:)`` is unchanged.
    public func runStructured<Output: Decodable & Sendable>(
        _ type: Output.Type,
        _ input: String,
        request: StructuredOutputRequest,
        session: (any Session)? = nil,
        observer: (any AgentObserver)? = nil
    ) async throws -> DecodedStructuredAgentResult<Output> {
        let result = try await runStructured(
            input,
            request: request,
            session: session,
            observer: observer
        )
        return try DecodedStructuredAgentResult<Output>.decoding(result, as: type)
    }

    /// Executes the agent and streams its events.
    ///
    /// ## Output guardrails and token streaming
    ///
    /// Output guardrails can only judge the finished output. When this agent
    /// has ``outputGuardrails``, `.output(.token)` events are therefore held
    /// until the guardrails pass, then released just before
    /// `.lifecycle(.completed)`. If a guardrail trips, the held tokens are
    /// discarded and the stream ends with `.lifecycle(.failed)`, so blocked
    /// text never reaches the consumer. To keep event order, any event that
    /// arrives after the first held token waits with it.
    ///
    /// The trade-off: with output guardrails there is no incremental token
    /// display. Without output guardrails, tokens stream live as before.
    /// A user-supplied `observer` always receives tokens live.
    ///
    /// ## Handoffs
    ///
    /// The stream has one `.lifecycle(.started)` and one terminal event, both
    /// for this agent. A handoff shows up as a `.handoff` event, followed by the
    /// target's tokens, tool calls, and iterations, but not by the target's own
    /// start and end. When the target has output guardrails, its tokens are held
    /// until those pass too. A user-supplied `observer` sees every agent's run.
    ///
    /// - Parameters:
    ///   - input: The user's input/query.
    ///   - session: Optional session for conversation history management.
    ///   - observer: Optional observer that also receives every callback.
    /// - Returns: A stream of ``AgentEvent`` values that ends after the
    ///   terminal lifecycle event, or throws the run's error.
    public func stream(_ input: String, session: (any Session)? = nil, observer: (any AgentObserver)? = nil) -> AsyncThrowingStream<AgentEvent, Error> {
        stream(input, attachments: [], session: session, observer: observer)
    }

    /// Executes the agent with images or audio and streams its events.
    ///
    /// Attachments work as in ``run(_:attachments:session:observer:)``, and
    /// events as in ``stream(_:session:observer:)``.
    ///
    /// - Parameters:
    ///   - input: The user's input/query. It can't be empty.
    ///   - attachments: Images or audio that belong to the input.
    ///   - session: Optional session for conversation history management.
    ///   - observer: Optional observer that also receives every callback.
    /// - Returns: A stream of ``AgentEvent`` values that ends after the
    ///   terminal lifecycle event, or throws the run's error.
    public func stream(
        _ input: String,
        attachments: [InferenceMessage.Attachment],
        session: (any Session)? = nil,
        observer: (any AgentObserver)? = nil
    ) -> AsyncThrowingStream<AgentEvent, Error> {
        let agent = self
        return StreamHelper.makeTrackedStream(bufferingPolicy: .unbounded) { continuation in
            // Create event bridge observer
            let streamObserver = EventStreamObserver(
                continuation: continuation,
                holdsOutputTokens: !agent.outputGuardrails.isEmpty
            )

            // Combine with user-provided observer
            let combinedObserver: any AgentObserver = if let userObserver = observer {
                CompositeObserver(observers: [userObserver, streamObserver])
            } else {
                streamObserver
            }

            do {
                _ = try await agent.run(
                    input,
                    attachments: attachments,
                    session: session,
                    observer: combinedObserver
                )
                continuation.finish()
            } catch {
                // Error is handled by EventStreamObserver.onError
                continuation.finish(throwing: error)
            }
        }
    }

    public func runWithResponse(
        _ input: String,
        session: (any Session)? = nil,
        observer: (any AgentObserver)? = nil
    ) async throws -> AgentResponse {
        let result = try await run(input, session: session, observer: observer)
        let responseID = responseID(from: result)
        return makeResponse(from: result, responseID: responseID)
    }

    /// Runs the agent once, continuing from a specific earlier response.
    ///
    /// The ID is sent as ``InferenceOptions/previousResponseId`` only to
    /// providers advertising ``InferenceProviderCapabilities/responseContinuation``
    /// and only for this run; it wins over
    /// ``AgentConfiguration/autoPreviousResponseId`` session tracking. Blank IDs
    /// are ignored.
    ///
    /// ```swift
    /// let first = try await agent.runWithResponse("Plan a trip to Lisbon")
    /// let next = try await agent.runWithResponse("Make it 3 days", continuing: first.responseId)
    /// ```
    ///
    /// - Parameters:
    ///   - input: The user's input/query.
    ///   - previousResponseId: The ``AgentResponse/responseId`` to continue from.
    ///   - session: Optional session for conversation history management.
    ///   - observer: Optional run observer.
    /// - Returns: The response for this run.
    public func runWithResponse(
        _ input: String,
        continuing previousResponseId: String,
        session: (any Session)? = nil,
        observer: (any AgentObserver)? = nil
    ) async throws -> AgentResponse {
        try await pinningPreviousResponseId(previousResponseId)
            .runWithResponse(input, session: session, observer: observer)
    }

    /// Fails before anything is sent when the provider would skip an attachment.
    private func checkAttachments(
        _ attachments: [InferenceMessage.Attachment],
        provider: any InferenceProvider
    ) throws {
        let capabilities = InferenceProviderCapabilities.resolved(for: provider)
        for attachment in attachments {
            let readable = switch attachment.kind {
            case .audio: capabilities.contains(.multimodalAudio)
            case .image: capabilities.contains(.multimodalImages)
            }
            guard readable else {
                throw AgentError.invalidInput(
                    reason: "The inference provider can't read \(attachment.kind.rawValue) attachments"
                )
            }
        }
    }

    func runInternal(
        _ input: String,
        attachments: [InferenceMessage.Attachment] = [],
        session: (any Session)? = nil,
        observer: (any AgentObserver)? = nil,
        structuredOutputRequest: StructuredOutputRequest?
    ) async throws -> InternalRunResult {
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AgentError.invalidInput(reason: "Input cannot be empty")
        }

        let resolvedDependencies = try await resolveTurnDependencies()
        try checkAttachments(attachments, provider: resolvedDependencies.provider)
        // Set once memory is attached, and released on every exit below.
        var memoryHooks = MemoryHooks.empty
        var trackedMemoryKey: ObjectIdentifier?

        let tracing = TracingHelper(
            tracer: resolvedDependencies.tracer,
            agentName: configuration.name.isEmpty ? "Agent" : configuration.name
        )
        await tracing.traceStart(input: input)

        // Notify observer of agent start
        await observer?.onAgentStart(context: nil, agent: self, input: input)

        do {
            let sessionWindow: SessionHistoryWindow = if let session {
                try await SessionHistoryWindow.load(from: session, limit: configuration.sessionHistoryLimit)
            } else {
                .empty
            }
            let attachedMemory = try await attachMemory(resolvedDependencies, session: session, window: sessionWindow)
            let dependencies = attachedMemory.dependencies
            trackedMemoryKey = attachedMemory.trackedMemoryKey
            memoryHooks = dependencies.memoryHooks
            await memoryHooks.beginMemorySession?()

            // Run input guardrails (with observer for event emission)
            let runner = GuardrailRunner(configuration: guardrailRunnerConfiguration, observer: observer)
            _ = try await runner.runInputGuardrails(inputGuardrails, input: input, context: nil)

            // Reset cancellation state and create result builder
            let resultBuilder = AgentResult.Builder()
            _ = resultBuilder.start()
            let responseID = UUID().uuidString
            _ = resultBuilder.setMetadata(Self.responseIDMetadataKey, .string(responseID))
            if let structuredOutputRequest {
                _ = resultBuilder.setMetadata(
                    Self.structuredOutputFormatMetadataKey,
                    .string(Self.structuredOutputFormatDescription(structuredOutputRequest.format))
                )
            }

            let sessionHistory = sessionWindow.messages
            let replayTranscript = SwarmTranscript(memoryMessages: sessionHistory)
            try replayTranscript.validateReplayCompatibility()

            // Create user message for this turn
            let userMessage = SwarmTranscriptCodec.encodeMessage(role: .user, content: input)

            // Execute the tool calling loop with session context
            let provider = dependencies.provider
            let executionContext = AgentContext(input: input)
            let runtimeEnvironment = runtimeEnvironment(for: provider, snapshot: dependencies.environmentSnapshot)
            let ownsToolLoop = provider.capabilities.contains(.providerOwnedToolLoop)
            let executionGate = ownsToolLoop ? ProviderOwnedLoopGate() : nil
            let pendingHandoff = OwnedLoopPendingHandoff()
            let toolLoopOutcome = try await AgentEnvironmentValues.$current.withValue(runtimeEnvironment) {
                var turnRunner = AgentTurnRunner(
                    agent: self,
                    request: AgentTurnRequest(
                        input: input,
                        attachments: attachments,
                        dependencies: dependencies,
                        sessionHistory: sessionHistory,
                        session: session,
                        resultBuilder: resultBuilder,
                        observer: observer,
                        tracing: tracing,
                        structuredOutputRequest: structuredOutputRequest,
                        executionContext: executionContext,
                        executionGate: executionGate,
                        pendingHandoff: pendingHandoff
                    )
                )
                do {
                    let approval = ToolApprovalScope.current.entering(handler: toolApprovalHandler)
                    return try await ToolApprovalScope.$current.withValue(approval) {
                        try await turnRunner.run()
                    }
                } catch {
                    await recordInterruptedTurn(
                        userMessage: userMessage,
                        transcriptMessages: turnRunner.turnTranscript.memoryMessages,
                        resultBuilder: resultBuilder,
                        session: session,
                        dependencies: dependencies
                    )
                    throw error
                }
            }

            _ = resultBuilder.setOutput(toolLoopOutcome.output)
            applyStructuredOutputMetadata(toolLoopOutcome.structuredOutput, to: resultBuilder)

            // Run output guardrails BEFORE storing in session/memory
            do {
                _ = try await runner.runOutputGuardrails(
                    outputGuardrails,
                    output: toolLoopOutcome.output,
                    agent: self,
                    context: nil
                )
            } catch {
                // Keep the record of tools that ran, without the blocked reply.
                var allowedMessages = toolLoopOutcome.transcriptMessages
                if allowedMessages.last?.role == .assistant {
                    allowedMessages.removeLast()
                }
                await recordInterruptedTurn(
                    userMessage: userMessage,
                    transcriptMessages: allowedMessages,
                    resultBuilder: resultBuilder,
                    session: session,
                    dependencies: dependencies
                )
                throw error
            }

            // Store turn in session for conversation persistence
            // Session is the source of truth for conversation history
            let turnItems = [userMessage] + toolLoopOutcome.transcriptMessages
            if let session {
                // Describe only this turn's items instead of re-reading the whole
                // session every run. The turn transcript is always built at the
                // current schema version, so the validation below is a defensive
                // invariant check that runs before the write; it does not detect
                // incompatible items already stored in the session.
                // `swarm.transcript.hash` is the hash of the items this turn appended.
                let turnTranscript = SwarmTranscript(memoryMessages: turnItems)
                try turnTranscript.validateReplayCompatibility()
                try await session.addItems(turnItems)

                _ = resultBuilder.setMetadata(
                    Self.transcriptSchemaVersionMetadataKey,
                    .string(turnTranscript.schemaVersion.rawValue)
                )
                if let transcriptHash = try? turnTranscript.transcriptHash() {
                    _ = resultBuilder.setMetadata(Self.transcriptHashMetadataKey, .string(transcriptHash))
                }
            }
            await recordTurnInMemory(turnItems, session: session, dependencies: dependencies)

            _ = resultBuilder.setMetadata(RuntimeMetadata.runtimeEngineKey, .string(RuntimeMetadata.nativeRuntimeEngineName))
            let result = resultBuilder.build()
            if configuration.autoPreviousResponseId, let session {
                let response = makeResponse(from: result, responseID: responseID)
                await runEnvironment.responseTracker.recordResponse(response, sessionId: session.sessionId)
            }
            await tracing.traceComplete(result: result, tokenUsage: resultBuilder.ownTokenUsage())

            // Notify observer of agent completion
            await observer?.onAgentEnd(context: nil, agent: self, result: result)

            await memoryHooks.endMemorySession?()
            if let trackedMemoryKey {
                await runEnvironment.defaultMemorySessionTracker.endRun(for: trackedMemoryKey)
            }
            return InternalRunResult(agentResult: result, structuredOutput: toolLoopOutcome.structuredOutput)
        } catch {
            let normalizedError = normalizeCancellation(error)
            // Notify observer of error
            await observer?.onError(context: nil, agent: self, error: normalizedError)
            await tracing.traceError(normalizedError)
            await memoryHooks.endMemorySession?()
            if let trackedMemoryKey {
                await runEnvironment.defaultMemorySessionTracker.endRun(for: trackedMemoryKey)
            }
            throw normalizedError
        }
    }

    func runtimeEnvironment(
        for provider: any InferenceProvider,
        snapshot: AgentEnvironment
    ) -> AgentEnvironment {
        AgentTurnDependencyResolver.runtimeEnvironment(snapshot, addingTokenCounterFrom: provider)
    }

    func applyStructuredOutputMetadata(
        _ structuredOutput: StructuredOutputResult?,
        to resultBuilder: AgentResult.Builder
    ) {
        guard let structuredOutput else { return }

        _ = resultBuilder.setMetadata(Self.structuredOutputJSONMetadataKey, .string(structuredOutput.rawJSON))
        _ = resultBuilder.setMetadata(Self.structuredOutputSourceMetadataKey, .string(structuredOutput.source.rawValue))
        _ = resultBuilder.setMetadata(
            Self.structuredOutputFormatMetadataKey,
            .string(Self.structuredOutputFormatDescription(structuredOutput.format))
        )
    }
}

/// A runtime that can pass images and audio to its model with the input.
protocol AttachmentRuntime: AgentRuntime {
    func stream(
        _ input: String,
        attachments: [InferenceMessage.Attachment],
        session: (any Session)?,
        observer: (any AgentObserver)?
    ) -> AsyncThrowingStream<AgentEvent, Error>
}

extension Agent: AttachmentRuntime {}
