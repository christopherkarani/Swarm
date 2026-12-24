// FoundationModelsInferenceProvider.swift
// Swarm Framework
//
// First-class Apple Foundation Models inference provider.
//
// This is Swarm's only built-in inference backend. Tool calling uses Apple's
// native `FoundationModels.Tool` protocol and guided generation.

import Foundation

#if canImport(FoundationModels)
import FoundationModels

/// Configuration for on-device Apple Foundation Models inference.
public struct FoundationModelsProviderConfiguration: Sendable, Equatable {
    /// Optional system instructions applied to each session.
    public var instructions: String?

    /// When true, prewarms the model after session creation.
    public var prewarmOnInit: Bool

    /// OS 27 owned-loop reasoning overlay. Capture ignores this today.
    ///
    /// Mapped onto Apple `ContextOptions.ReasoningLevel` — this property is
    /// not named `ContextOptions`.
    public var reasoningLevel: FoundationModelsReasoningLevel?

    /// Creates a configuration.
    public init(
        instructions: String? = nil,
        prewarmOnInit: Bool = false,
        reasoningLevel: FoundationModelsReasoningLevel? = nil
    ) {
        self.instructions = instructions
        self.prewarmOnInit = prewarmOnInit
        self.reasoningLevel = reasoningLevel
    }

    /// Default configuration with no instructions and no prewarm.
    public static let `default` = FoundationModelsProviderConfiguration()
}

/// On-device inference provider backed by Apple Foundation Models.
///
/// ## Conversation history
///
/// `LanguageModelSession.respond(to:)` accepts a `Prompt`, not a role-tagged
/// message array. **Capture mode** (default) creates a fresh session per request.
/// Representable history is rehydrated as `LanguageModelSession(model:tools:transcript:)`.
/// Messages that cannot be represented (assistant tool-call metadata, extra
/// system text) still flatten into a role-labeled `Prompt`.
///
/// **Provider-owned tool loop** (``foundationModelsOwningToolLoop()``) keeps
/// a `LanguageModelSession` for the agent run so Apple's transcript and KV cache
/// can be reused. Memory is injected when that session is created, not on every
/// inner tool iteration. The session is discarded when tools or instructions
/// change, the conversation id changes, generation fails, or the provider is
/// deallocated.
///
/// ## Token usage
///
/// On OS 27, ``InferenceResponse/usage`` comes from
/// `LanguageModelSession.Response.usage` (`input.totalTokenCount` /
/// `output.totalTokenCount`). On OS 26 that field does not exist, so usage
/// stays `nil`. Swarm does not estimate or fabricate token counts.
///
/// ## First-class Apple platform path
///
/// ```swift
/// let agent = try Agent(
///     "Be helpful.",
///     inferenceProvider: .foundationModels()
/// )
/// ```
///
/// ## Tool calling
///
/// Swarm tools are bridged to `FoundationModels.Tool` at request time. The model
/// produces structured arguments via guided generation.
///
/// **Capture mode (default):** a capture tool records the model's `ToolCalls`
/// group and then throws, which ends Apple's turn at once. Swarm recovers
/// **all** calls of that group and executes them in the agent loop with
/// guardrails, observers, and retries intact. Assistant text that came before
/// the calls is preserved when Apple's transcript holds it.
///
/// **Structured outputs:** ``generateStructured`` uses native guided
/// generation (`respond(to:schema:)`) when the JSON Schema maps onto
/// `GenerationSchema`. ``StructuredOutputFormat/jsonObject`` and schemas
/// outside that subset stay prompt-instruction + parse, labeled
/// ``StructuredOutputResult/Source/promptFallback``.
///
/// **Provider-owned tool loop:** construct
/// ``InferenceProvider/foundationModelsOwningToolLoop()``. Agent calls
/// ``generateWithToolCalls(messages:tools:options:toolExecutor:)``; this
/// adapter executes tools inside Apple's session and returns a finished turn.
/// Capture remains ``foundationModels()``.
///
/// ## Dynamic profiles
///
/// Pass a Swarm ``DynamicAgentProfile`` to re-resolve instructions, tool filters,
/// generation overrides, and history policy on every capture turn. It is a
/// Swarm type, separate from Apple's `LanguageModelSession.DynamicProfile`
/// (OS 27). Capture still uses the Swarm model.
/// Owned-loop renders the resolved Swarm profile onto a native Apple
/// `LanguageModelSession(profile:)` on OS 27 without changing
/// `.foundationModels(profile:)` call sites.
///
/// ```swift
/// let mode = ProfileMode(Phase.brainstorm)
/// let profile = ModeSwitchingDynamicProfile(mode: mode) { phase in
///     switch phase {
///     case .brainstorm:
///         AgentProfile(id: "brainstorm", instructions: "Ideate freely.",
///                      generation: .init(temperature: 1.0))
///     case .review:
///         AgentProfile(id: "review", instructions: "Be precise.",
///                      history: .dropToolTranscriptAndKeepLast(count: 12))
///     }
/// }
/// let provider: any InferenceProvider = .foundationModels(profile: profile)
/// ```
///
/// ## Naming note
///
/// Apple's framework and Swarm both define a public type named `Tool`. Prefer
/// module-qualified names (`Swarm.Tool` / `FoundationModels.Tool`) when both
/// modules are imported, or use Swarm's `@Tool` macro / `AnyJSONTool` surface
/// without importing FoundationModels in app code.
@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@available(tvOS, unavailable)
@available(watchOS, unavailable)
public struct FoundationModelsInferenceProvider: InferenceProvider,
    InferenceProviderMetadata
{
    private let configuration: FoundationModelsProviderConfiguration
    private let dynamicProfile: (any DynamicAgentProfile)?
    let sessionModel: FoundationModelsSessionModel
    private let ownsToolLoop: Bool
    let nativeSessionStore = FoundationModelsNativeSessionStore()

    /// Whether ``SystemLanguageModel/default`` is currently available.
    public static var isAvailable: Bool {
        isAvailable(.default)
    }

    /// Whether the supplied Apple `SystemLanguageModel` is available.
    ///
    /// Pass a use-case model (`SystemLanguageModel(useCase:)`) to check that
    /// variant. This is not a Swarm type and not Apple's `LanguageModel` box
    /// for Private Cloud Compute — use the OS 27 `LanguageModel` factory.
    public static func isAvailable(_ model: SystemLanguageModel) -> Bool {
        model.availability == .available
    }

    /// Why ``SystemLanguageModel/default`` can't be used right now, or `nil`
    /// when it is available.
    ///
    /// ```swift
    /// if let problem = FoundationModelsInferenceProvider.unavailability {
    ///     showNotice(problem.message)
    /// }
    /// ```
    public static var unavailability: FoundationModelsUnavailability? {
        unavailability(of: .default)
    }

    /// Why the supplied `SystemLanguageModel` can't be used right now, or `nil`
    /// when it is available.
    public static func unavailability(of model: SystemLanguageModel) -> FoundationModelsUnavailability? {
        FoundationModelsUnavailability(model.availability)
    }

    /// Why Private Cloud Compute can't be used right now, or `nil` when it is
    /// available.
    ///
    /// An exhausted daily quota is not an unavailable model. Check it with
    /// ``isPrivateCloudComputeAvailable(_:)``.
    @available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
    public static func unavailability(
        of model: PrivateCloudComputeLanguageModel
    ) -> FoundationModelsUnavailability? {
        FoundationModelsUnavailability(model.availability)
    }

    /// Creates a provider when Foundation Models are available; otherwise `nil`.
    ///
    /// Read ``unavailability(of:)-(SystemLanguageModel)`` for the reason.
    public static func ifAvailable(
        configuration: FoundationModelsProviderConfiguration = .default,
        profile: (any DynamicAgentProfile)? = nil,
        ownsToolLoop: Bool = false,
        model: SystemLanguageModel = .default
    ) -> FoundationModelsInferenceProvider? {
        guard isAvailable(model) else { return nil }
        return FoundationModelsInferenceProvider(
            configuration: configuration,
            profile: profile,
            ownsToolLoop: ownsToolLoop,
            model: model
        )
    }

    /// Creates a provider when `model` is available; otherwise `nil`.
    ///
    /// Does not fall back to ``SystemLanguageModel/default``. Construct an
    /// on-device provider yourself when PCC or another `LanguageModel` is off.
    @available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
    public static func ifAvailable(
        model: some LanguageModel,
        configuration: FoundationModelsProviderConfiguration = .default,
        profile: (any DynamicAgentProfile)? = nil,
        ownsToolLoop: Bool = false
    ) -> FoundationModelsInferenceProvider? {
        guard FoundationModelsSessionModel.isAvailable(model) else { return nil }
        return FoundationModelsInferenceProvider(
            model: model,
            configuration: configuration,
            profile: profile,
            ownsToolLoop: ownsToolLoop
        )
    }

    /// Whether Private Cloud Compute can serve requests right now.
    ///
    /// True when the model's `availability` is `.available` and its daily
    /// quota is not exhausted (`quotaUsage.isLimitReached` is false).
    @available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
    public static func isPrivateCloudComputeAvailable(
        _ model: PrivateCloudComputeLanguageModel = .init()
    ) -> Bool {
        model.availability == .available && !model.quotaUsage.isLimitReached
    }

    /// Creates a Private Cloud Compute provider when quota allows; otherwise `nil`.
    ///
    /// Returns nil when PCC is unavailable or its daily quota is exhausted.
    /// Does not fall back to ``SystemLanguageModel/default``.
    @available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
    public static func privateCloudComputeIfAvailable(
        configuration: FoundationModelsProviderConfiguration = .default,
        profile: (any DynamicAgentProfile)? = nil,
        ownsToolLoop: Bool = false,
        model: PrivateCloudComputeLanguageModel = .init()
    ) -> FoundationModelsInferenceProvider? {
        guard isPrivateCloudComputeAvailable(model) else { return nil }
        return FoundationModelsInferenceProvider(
            model: model,
            configuration: configuration,
            profile: profile,
            ownsToolLoop: ownsToolLoop
        )
    }

    /// Creates a Foundation Models provider.
    ///
    /// - Parameters:
    ///   - configuration: Session configuration.
    ///   - profile: Optional dynamic profile resolved every generation turn.
    ///   - ownsToolLoop: When true, this adapter advertises a provider-owned
    ///     tool loop and executes tools via the call's ``ToolCallExecutor``.
    ///   - model: Apple `SystemLanguageModel` used for the session. Defaults to
    ///     ``SystemLanguageModel/default``.
    public init(
        configuration: FoundationModelsProviderConfiguration = .default,
        profile: (any DynamicAgentProfile)? = nil,
        ownsToolLoop: Bool = false,
        model: SystemLanguageModel = .default
    ) {
        self.configuration = configuration
        self.dynamicProfile = profile
        self.sessionModel = .system(model)
        self.ownsToolLoop = ownsToolLoop
    }

    /// Creates a provider backed by an Apple `LanguageModel` (OS 27+).
    ///
    /// Use ``PrivateCloudComputeLanguageModel`` or any other
    /// `FoundationModels.LanguageModel`. This does not accept a Swarm
    /// ``DynamicAgentProfile`` in the `model` position — pass that as `profile:`.
    ///
    /// `ifAvailable(model:)` returns `nil` when the concrete model's
    /// `availability` is not `.available`. It does not silently fall back
    /// to ``SystemLanguageModel/default``.
    @available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
    public init(
        model: some LanguageModel,
        configuration: FoundationModelsProviderConfiguration = .default,
        profile: (any DynamicAgentProfile)? = nil,
        ownsToolLoop: Bool = false
    ) {
        self.configuration = configuration
        self.dynamicProfile = profile
        self.sessionModel = .languageModel(model)
        self.ownsToolLoop = ownsToolLoop
    }

    // MARK: - Metadata

    public var providerName: String? { "foundationmodels" }
    public var modelName: String? {
        if let profileID = dynamicProfile?.resolve().id, !profileID.isEmpty {
            return "\(sessionModel.displayName)/\(profileID)"
        }
        return sessionModel.displayName
    }
    public var endpointURL: URL? { nil }

    public var capabilities: InferenceProviderCapabilities {
        var capabilities: InferenceProviderCapabilities = [
            .conversationMessages,
            .nativeToolCalling,
            .structuredOutputs,
            .emptyToolLists,
        ]
        if sessionModel.runsOnDevice {
            capabilities.insert(.privateInference)
        }
        if ownsToolLoop {
            capabilities.insert(.providerOwnedToolLoop)
        }
        if #available(macOS 27.0, iOS 27.0, visionOS 27.0, *) {
            capabilities.insert(.multimodalImages)
        }
        return capabilities
    }

    // MARK: - InferenceProvider

    public func generate(prompt: String, options: InferenceOptions) async throws -> String {
        try await generate(messages: [.user(prompt)], options: options)
    }

    public func stream(
        messages: [InferenceMessage],
        options: InferenceOptions
    ) -> AsyncThrowingStream<String, Error> {
        let resolved = resolveTurn(messages: messages, tools: [], options: options)
        let generationOptions = makeGenerationOptions(from: resolved.options, hasTools: false)
        return StreamHelper.makeTrackedStream(bufferingPolicy: .unbounded) { continuation in
            try requireAvailableModel()
            var previous = ""
            do {
                try await FoundationModelsContextBudget.withOverflowRetry(
                    messages: resolved.messages,
                    profile: envelopeProfile(options: resolved.options),
                    // The caller already has the first tokens, so a second
                    // attempt would repeat them.
                    canRetry: { previous.isEmpty },
                    attempt: { fitted in
                        let (session, promptText, promptImages) = makeCaptureTurn(
                            tools: [],
                            messages: fitted,
                            flattenTools: [],
                            options: resolved.options
                        )
                        let promptStream = captureStream(
                            session: session,
                            text: promptText,
                            images: promptImages,
                            options: generationOptions
                        )
                        for try await snapshot in promptStream {
                            let current = snapshot.content
                            let delta: String
                            if current.hasPrefix(previous) {
                                delta = String(current.dropFirst(previous.count))
                            } else {
                                delta = current
                            }
                            previous = current
                            if !delta.isEmpty {
                                continuation.yield(delta)
                            }
                        }
                    }
                )
                continuation.finish()
            } catch is CancellationError {
                throw AgentError.cancelled
            } catch {
                throw mapError(error)
            }
        }
    }

    public func generateWithToolCalls(
        prompt: String,
        tools: [ToolSchema],
        options: InferenceOptions
    ) async throws -> InferenceResponse {
        try await generateWithToolCalls(
            messages: [.user(prompt)],
            tools: tools,
            options: options,
            toolExecutor: nil
        )
    }

    // MARK: - Structured message inference

    public func generate(messages: [InferenceMessage], options: InferenceOptions) async throws -> String {
        let resolved = resolveTurn(messages: messages, tools: [], options: options)
        return try await captureResponse(
            messages: resolved.messages,
            tools: [],
            options: resolved.options
        ).content ?? ""
    }

    public func generateWithToolCalls(
        messages: [InferenceMessage],
        tools: [ToolSchema],
        options: InferenceOptions,
        toolExecutor: ToolCallExecutor?
    ) async throws -> InferenceResponse {
        // Without tools there is no loop to own, so no executor is needed.
        if ownsToolLoop, let toolExecutor {
            return try await completeProviderOwnedToolLoop(
                messages: messages,
                tools: tools,
                options: options,
                toolExecutor: toolExecutor
            )
        }
        return try await generateWithToolCalls(messages: messages, tools: tools, options: options)
    }

    // No `streamWithToolCalls` override: Foundation Models has no native
    // tool-call stream, so the protocol default's shared finished-turn emitter
    // is used verbatim. Its closure dispatches into
    // `generateWithToolCalls(messages:tools:options:toolExecutor:)` below.

    public func generateWithToolCalls(
        messages: [InferenceMessage],
        tools: [ToolSchema],
        options: InferenceOptions
    ) async throws -> InferenceResponse {
        if ownsToolLoop, !tools.isEmpty {
            throw AgentError.providerOwnedToolLoopRequiresExecutor
        }

        let resolved = resolveTurn(messages: messages, tools: tools, options: options)
        return try await captureResponse(
            messages: resolved.messages,
            tools: resolved.options.toolChoice == ToolChoice.none ? [] : resolved.tools,
            options: resolved.options
        )
    }

    /// One capture turn, retried once with a smaller prompt when Apple reports
    /// a context overflow.
    private func captureResponse(
        messages: [InferenceMessage],
        tools: [ToolSchema],
        options: InferenceOptions
    ) async throws -> InferenceResponse {
        try requireAvailableModel()
        do {
            return try await FoundationModelsContextBudget.withOverflowRetry(
                messages: messages,
                profile: envelopeProfile(options: options, tools: tools)
            ) { fitted in
                try await captureOnce(messages: fitted, tools: tools, options: options)
            }
        } catch {
            throw mapError(error)
        }
    }

    private func captureOnce(
        messages: [InferenceMessage],
        tools: [ToolSchema],
        options: InferenceOptions
    ) async throws -> InferenceResponse {
        let store = FoundationModelsToolCaptureStore()
        let captureTools: [any FoundationModels.Tool]
        do {
            captureTools = try FoundationModelsToolBridge.makeCaptureTools(from: tools, store: store)
        } catch {
            throw AgentError.generationFailed(
                reason: "Failed to bridge Swarm tools to FoundationModels.Tool: \(error)"
            )
        }
        let (session, prompt, images) = makeCaptureTurn(
            tools: captureTools,
            messages: messages,
            flattenTools: tools,
            options: options
        )
        let startCount = session.transcript.count
        await store.attach(session)

        do {
            let response = try await respondToTurn(
                session: session,
                text: prompt,
                images: images,
                options: makeGenerationOptions(from: options, hasTools: !tools.isEmpty)
            )
            return InferenceResponse(
                content: applyStopSequences(response.content, options: options),
                toolCalls: [],
                finishReason: .completed,
                usage: FoundationModelsUsageMapping.tokenUsage(from: response)
            )
        } catch {
            // A cancelled run must not go on to execute the captured tools.
            try Task.checkCancellation()
            guard let captured = await FoundationModelsToolBridge.inferenceResponse(
                store: store,
                turnEntries: Array(session.transcript.dropFirst(startCount)),
                error: error
            ) else {
                throw error
            }
            return captured.withUsage(FoundationModelsUsageMapping.tokenUsage(of: session))
        }
    }

    // MARK: - Structured output

    public func generateStructured(
        prompt: String,
        request: StructuredOutputRequest,
        options: InferenceOptions
    ) async throws -> StructuredOutputResult {
        try await generateStructured(messages: [.user(prompt)], request: request, options: options)
    }

    public func generateStructured(
        messages: [InferenceMessage],
        request: StructuredOutputRequest,
        options: InferenceOptions
    ) async throws -> StructuredOutputResult {
        try requireAvailableModel()
        let resolved = resolveTurn(messages: messages, tools: [], options: options)
        switch FoundationModelsStructuredSchemaMapping.evaluate(request) {
        case let .mapped(mapped):
            do {
                let schema = try FoundationModelsSchemaConversion.generationSchema(from: mapped)
                var promptOptions = resolved.options
                promptOptions.structuredOutput = nil
                let response = try await FoundationModelsContextBudget.withOverflowRetry(
                    messages: resolved.messages,
                    profile: envelopeProfile(options: resolved.options, structuredOutput: request)
                ) { fitted in
                    let (session, text, images) = makeCaptureTurn(
                        tools: [],
                        messages: fitted,
                        flattenTools: [],
                        options: promptOptions
                    )
                    return try await session.respond(
                        to: multimodalPrompt(text: text, images: images) ?? Prompt(text),
                        schema: schema,
                        includeSchemaInPrompt: true,
                        options: makeGenerationOptions(from: resolved.options, hasTools: false)
                    )
                }
                return StructuredOutputResult(
                    format: request.format,
                    rawJSON: response.content.jsonString,
                    value: FoundationModelsSchemaConversion.sendableValue(from: response.content),
                    source: .providerNative
                )
            } catch is GenerationSchema.SchemaError {
                return try await generateStructuredPromptFallback(
                    messages: messages,
                    request: request,
                    options: options
                )
            } catch {
                throw mapError(error)
            }
        case .unsupported:
            return try await generateStructuredPromptFallback(
                messages: messages,
                request: request,
                options: options
            )
        }
    }

    private func generateStructuredPromptFallback(
        messages: [InferenceMessage],
        request: StructuredOutputRequest,
        options: InferenceOptions
    ) async throws -> StructuredOutputResult {
        var structuredOptions = options
        structuredOptions.structuredOutput = request
        let text = try await generate(messages: messages, options: structuredOptions)
        return try StructuredOutputParser.parse(text, request: request, source: .promptFallback)
    }

    // MARK: - Session helpers

    func resolveTurn(
        messages: [InferenceMessage],
        tools: [ToolSchema],
        options: InferenceOptions
    ) -> (
        messages: [InferenceMessage],
        tools: [ToolSchema],
        options: InferenceOptions,
        instructions: String?
    ) {
        DynamicProfileResolution.apply(
            dynamicProfile?.resolve(),
            messages: messages,
            tools: tools,
            options: options,
            baseInstructions: configuration.instructions
        )
    }

    /// Prompt budget for one turn: the window minus room for the answer and
    /// the schemas sent along.
    func envelopeProfile(
        options: InferenceOptions = .default,
        tools: [ToolSchema] = [],
        structuredOutput: StructuredOutputRequest? = nil
    ) async -> ContextProfile {
        await FoundationModelsContextBudget.profile(
            contextSize: sessionModel.contextSize,
            maxResponseTokens: options.maxTokens,
            schemaTokens: FoundationModelsContextBudget.schemaTokens(
                tools: tools,
                structuredOutput: structuredOutput
            )
        )
    }

    /// Throws with Apple's reason when the model can't be used right now.
    func requireAvailableModel() throws {
        if let problem = sessionModel.unavailability() {
            throw AgentError.inferenceProviderUnavailable(reason: problem.message)
        }
    }

    /// Capture turn: rehydrate `Transcript` when history is representable,
    /// otherwise flatten into a `Prompt`. ``FoundationModelsTranscriptSeed``
    /// owns that choice; this only builds the session. A leading system message
    /// becomes the session's `Instructions`.
    ///
    /// `images` carries the pending turn's image sidecars; callers send them
    /// via ``multimodalPrompt(text:images:)`` on OS 27.
    func makeCaptureTurn(
        tools: [any FoundationModels.Tool],
        messages: [InferenceMessage],
        flattenTools: [ToolSchema],
        options: InferenceOptions
    ) -> (session: LanguageModelSession, prompt: String, images: [PendingImage]) {
        let (instructions, conversation) = DynamicProfileResolution.splitInstructions(from: messages)
        switch FoundationModelsTranscriptSeed.resolve(
            messages: conversation,
            instructions: instructions,
            tools: flattenTools,
            options: options
        ) {
        case let .rehydrate(entries, prompt, images):
            if let transcript = FoundationModelsTranscriptSeed.makeTranscript(from: entries) {
                return (makeSession(tools: tools, transcript: transcript), prompt, images)
            }
            return (makeSession(tools: tools, instructions: instructions), prompt, images)
        case let .flatten(prompt, images):
            return (makeSession(tools: tools, instructions: instructions), prompt, images)
        }
    }

    /// Multimodal `Prompt` for a pending turn, or nil for the text path.
    ///
    /// Nil when there are no images or the OS predates image attachments
    /// (OS 27). Callers fall back to the plain-text prompt string.
    func multimodalPrompt(text: String, images: [PendingImage]) -> Prompt? {
        guard !images.isEmpty else { return nil }
        if #available(macOS 27.0, iOS 27.0, visionOS 27.0, *) {
            return FoundationModelsImageAttachments.prompt(text: text, images: images)
        }
        return nil
    }

    /// One capture `respond`, multimodal when the pending turn has images.
    func respondToTurn(
        session: LanguageModelSession,
        text: String,
        images: [PendingImage],
        options: GenerationOptions
    ) async throws -> LanguageModelSession.Response<String> {
        if let multimodal = multimodalPrompt(text: text, images: images) {
            return try await session.respond(to: multimodal, options: options)
        }
        return try await session.respond(to: text, options: options)
    }

    /// Capture `streamResponse`, multimodal when the pending turn has images.
    func captureStream(
        session: LanguageModelSession,
        text: String,
        images: [PendingImage],
        options: GenerationOptions
    ) -> LanguageModelSession.ResponseStream<String> {
        if let multimodal = multimodalPrompt(text: text, images: images) {
            return session.streamResponse(to: multimodal, options: options)
        }
        return session.streamResponse(to: text, options: options)
    }

    func makeSession(
        tools: [any FoundationModels.Tool],
        instructions: String?
    ) -> LanguageModelSession {
        let session: LanguageModelSession
        if let instructions, !instructions.isEmpty {
            session = sessionModel.makeSession(tools: tools, instructions: instructions)
        } else {
            session = sessionModel.makeSession(tools: tools, instructions: nil)
        }

        if configuration.prewarmOnInit {
            session.prewarm(promptPrefix: nil)
        }
        return session
    }

    func makeSession(
        tools: [any FoundationModels.Tool],
        transcript: Transcript
    ) -> LanguageModelSession {
        let session = sessionModel.makeSession(tools: tools, transcript: transcript)
        if configuration.prewarmOnInit {
            session.prewarm(promptPrefix: nil)
        }
        return session
    }

    /// Owned-loop session from a resolved turn snapshot.
    ///
    /// OS 27 builds `LanguageModelSession(profile:history:)`; older systems
    /// use the legacy construction. Honors `prewarmOnInit` like `makeSession`.
    func makeProfileSession(
        tools: [any FoundationModels.Tool],
        snapshot: FoundationModelsOwnedLoopSnapshot,
        history: Transcript?
    ) -> LanguageModelSession {
        let session = sessionModel.makeProfileSession(
            tools: tools,
            snapshot: snapshot,
            history: history
        )
        if configuration.prewarmOnInit {
            session.prewarm(promptPrefix: nil)
        }
        return session
    }

    /// - Parameter hasTools: Pass false for a turn without tools. A required
    ///   tool call could never be made there, so the mode is left out.
    func makeGenerationOptions(from options: InferenceOptions, hasTools: Bool) -> GenerationOptions {
        var generationOptions = FoundationModelsGenerationOptions.make(from: options)
        if #available(macOS 27.0, iOS 27.0, visionOS 27.0, *), !hasTools {
            generationOptions.toolCallingMode = nil
        }
        return generationOptions
    }

    /// Owned-loop OS 27 reasoning overlay. Capture ignores this.
    var ownedLoopReasoningLevel: FoundationModelsReasoningLevel? {
        configuration.reasoningLevel
    }

    func applyStopSequences(_ content: String, options: InferenceOptions) -> String {
        var result = content
        var earliestStop: String.Index?
        for stopSequence in options.stopSequences {
            if let range = result.range(of: stopSequence) {
                if earliestStop == nil || range.lowerBound < earliestStop! {
                    earliestStop = range.lowerBound
                }
            }
        }
        if let stop = earliestStop {
            result = String(result[..<stop])
        }
        return result
    }

    func mapError(_ error: Error) -> AgentError {
        FoundationModelsErrorMapping.map(error)
    }
}

extension InferenceResponse {
    fileprivate func withUsage(_ usage: TokenUsage?) -> InferenceResponse {
        guard let usage else { return self }
        return InferenceResponse(
            content: content,
            toolCalls: toolCalls,
            finishReason: finishReason,
            usage: self.usage ?? usage,
            transcriptMessages: transcriptMessages
        )
    }
}

// MARK: - Dot-syntax entry points

@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@available(tvOS, unavailable)
@available(watchOS, unavailable)
public extension InferenceProvider where Self == FoundationModelsInferenceProvider {
    /// Creates an on-device Apple Foundation Models provider.
    ///
    /// Prefer this for macOS/iOS apps that want first-class Apple Intelligence
    /// integration. For custom backends, inject any ``InferenceProvider``.
    static func foundationModels(
        configuration: FoundationModelsProviderConfiguration = .default,
        model: SystemLanguageModel = .default
    ) -> FoundationModelsInferenceProvider {
        FoundationModelsInferenceProvider(configuration: configuration, model: model)
    }

    /// Creates an on-device adapter that owns the tool loop.
    ///
    /// Agent supplies a ``ToolCallExecutor`` on each tool-calling call and
    /// does not iterate. Capture remains ``foundationModels()``.
    static func foundationModelsOwningToolLoop(
        configuration: FoundationModelsProviderConfiguration = .default,
        model: SystemLanguageModel = .default
    ) -> FoundationModelsInferenceProvider {
        FoundationModelsInferenceProvider(
            configuration: configuration,
            ownsToolLoop: true,
            model: model
        )
    }

    /// Creates an on-device Apple Foundation Models provider with instructions.
    static func foundationModels(
        instructions: String,
        prewarmOnInit: Bool = false
    ) -> FoundationModelsInferenceProvider {
        FoundationModelsInferenceProvider(
            configuration: FoundationModelsProviderConfiguration(
                instructions: instructions,
                prewarmOnInit: prewarmOnInit
            )
        )
    }

    /// Creates an on-device adapter that owns the tool loop, with instructions.
    static func foundationModelsOwningToolLoop(
        instructions: String,
        prewarmOnInit: Bool = false
    ) -> FoundationModelsInferenceProvider {
        FoundationModelsInferenceProvider(
            configuration: FoundationModelsProviderConfiguration(
                instructions: instructions,
                prewarmOnInit: prewarmOnInit
            ),
            ownsToolLoop: true
        )
    }

    /// Creates an on-device provider driven by a Swarm ``DynamicAgentProfile``.
    ///
    /// The profile is re-resolved every generation turn (instructions, tools,
    /// generation overrides, history policy).
    static func foundationModels(
        profile: some DynamicAgentProfile,
        configuration: FoundationModelsProviderConfiguration = .default,
        model: SystemLanguageModel = .default
    ) -> FoundationModelsInferenceProvider {
        FoundationModelsInferenceProvider(
            configuration: configuration,
            profile: profile,
            model: model
        )
    }

    /// Creates an on-device owned-loop adapter driven by a Swarm ``DynamicAgentProfile``.
    static func foundationModelsOwningToolLoop(
        profile: some DynamicAgentProfile,
        configuration: FoundationModelsProviderConfiguration = .default,
        model: SystemLanguageModel = .default
    ) -> FoundationModelsInferenceProvider {
        FoundationModelsInferenceProvider(
            configuration: configuration,
            profile: profile,
            ownsToolLoop: true,
            model: model
        )
    }

    /// Creates a provider backed by an Apple `LanguageModel` (OS 27+).
    ///
    /// Pass ``PrivateCloudComputeLanguageModel`` or another `LanguageModel`.
    /// Swarm ``DynamicAgentProfile`` is the `profile:` argument, not `model:`.
    @available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
    static func foundationModels(
        model: some LanguageModel,
        configuration: FoundationModelsProviderConfiguration = .default,
        profile: (any DynamicAgentProfile)? = nil
    ) -> FoundationModelsInferenceProvider {
        FoundationModelsInferenceProvider(
            model: model,
            configuration: configuration,
            profile: profile
        )
    }

    /// Owned-loop adapter backed by an Apple `LanguageModel` (OS 27+).
    @available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
    static func foundationModelsOwningToolLoop(
        model: some LanguageModel,
        configuration: FoundationModelsProviderConfiguration = .default,
        profile: (any DynamicAgentProfile)? = nil
    ) -> FoundationModelsInferenceProvider {
        FoundationModelsInferenceProvider(
            model: model,
            configuration: configuration,
            profile: profile,
            ownsToolLoop: true
        )
    }

    /// Creates a Private Cloud Compute provider (OS 27+).
    ///
    /// Longer context and reasoning levels, still Apple-hosted. Prefer
    /// ``FoundationModelsInferenceProvider/privateCloudComputeIfAvailable(configuration:profile:ownsToolLoop:model:)``
    /// when the call site must handle exhausted daily quota.
    @available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
    static func privateCloudCompute(
        configuration: FoundationModelsProviderConfiguration = .default,
        profile: (any DynamicAgentProfile)? = nil,
        ownsToolLoop: Bool = false
    ) -> FoundationModelsInferenceProvider {
        FoundationModelsInferenceProvider(
            model: PrivateCloudComputeLanguageModel(),
            configuration: configuration,
            profile: profile,
            ownsToolLoop: ownsToolLoop
        )
    }

    /// Creates a Private Cloud Compute provider when quota allows (OS 27+).
    ///
    /// Nil when PCC is unavailable or its daily quota is exhausted.
    @available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
    static func privateCloudComputeIfAvailable(
        configuration: FoundationModelsProviderConfiguration = .default,
        profile: (any DynamicAgentProfile)? = nil,
        ownsToolLoop: Bool = false
    ) -> FoundationModelsInferenceProvider? {
        FoundationModelsInferenceProvider.privateCloudComputeIfAvailable(
            configuration: configuration,
            profile: profile,
            ownsToolLoop: ownsToolLoop
        )
    }
}

#else

/// Stub configuration when FoundationModels is unavailable (e.g. Linux CI).
public struct FoundationModelsProviderConfiguration: Sendable, Equatable {
    public var instructions: String?
    public var prewarmOnInit: Bool
    public var reasoningLevel: FoundationModelsReasoningLevel?

    public init(
        instructions: String? = nil,
        prewarmOnInit: Bool = false,
        reasoningLevel: FoundationModelsReasoningLevel? = nil
    ) {
        self.instructions = instructions
        self.prewarmOnInit = prewarmOnInit
        self.reasoningLevel = reasoningLevel
    }

    public static let `default` = FoundationModelsProviderConfiguration()
}

#endif
