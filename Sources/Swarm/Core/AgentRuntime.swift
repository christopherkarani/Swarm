// AgentRuntime.swift
// Swarm Framework
//
// Core AgentRuntime protocol and related inference types.

import Foundation

// MARK: - AgentRuntime

/// A protocol defining the core behavior of an AI agent.
///
/// Agents are autonomous entities that can reason about tasks, use tools,
/// and maintain context across interactions. This protocol defines the
/// minimal interface that all agent implementations must support.
///
/// ## Guardrails
///
/// Agents can have input and output guardrails for validation and safety:
/// - Input guardrails validate user input before processing
/// - Output guardrails validate agent responses before returning
///
/// Example:
/// ```swift
/// let agent = try Agent("You are a helpful assistant.") {
///     CalculatorTool()
///     DateTimeTool()
/// }
/// let result = try await agent.run("What's 2+2?")
/// print(result.output)
/// ```
public protocol AgentRuntime: Sendable {
    /// The display name of this agent.
    ///
    /// Returns the agent's configured name. Used for logging, tracing,
    /// handoff identification, and multi-agent coordination.
    nonisolated var name: String { get }

    /// The tools available to this agent.
    nonisolated var tools: [any AnyJSONTool] { get }

    /// Instructions that define the agent's behavior and role.
    nonisolated var instructions: String { get }

    /// Configuration settings for the agent.
    nonisolated var configuration: AgentConfiguration { get }

    /// Optional memory system for context management.
    nonisolated var memory: (any Memory)? { get }

    /// Optional custom inference provider.
    nonisolated var inferenceProvider: (any InferenceProvider)? { get }

    /// Optional tracer for observability.
    nonisolated var tracer: (any Tracer)? { get }

    /// Input guardrails that validate user input before processing.
    ///
    /// Guardrails are executed in order. If any guardrail triggers a tripwire,
    /// execution stops and throws `GuardrailError.inputTripwireTriggered`.
    nonisolated var inputGuardrails: [any InputGuardrail] { get }

    /// Output guardrails that validate agent responses before returning.
    ///
    /// Guardrails are executed in order after the agent produces output.
    /// If any guardrail triggers a tripwire, throws `GuardrailError.outputTripwireTriggered`.
    nonisolated var outputGuardrails: [any OutputGuardrail] { get }

    /// Configured handoffs for this agent.
    ///
    /// Handoffs define how this agent can transfer execution to other agents,
    /// including callbacks, filters, and enablement checks.
    nonisolated var handoffs: [AnyHandoffConfiguration] { get }

    /// Executes the agent with the given input and returns a result.
    /// - Parameters:
    ///   - input: The user's input/query.
    ///   - session: Optional session for conversation history management.
    ///   - observer: Optional observer for lifecycle callbacks.
    /// - Returns: The result of the agent's execution.
    /// - Throws: `AgentError` if execution fails, or `GuardrailError` if guardrails trigger.
    func run(_ input: String, session: (any Session)?, observer: (any AgentObserver)?) async throws -> AgentResult

    /// Streams the agent's execution, yielding events as they occur.
    /// - Parameters:
    ///   - input: The user's input/query.
    ///   - session: Optional session for conversation history management.
    ///   - observer: Optional observer for lifecycle callbacks.
    /// - Returns: An async stream of agent events.
    nonisolated func stream(_ input: String, session: (any Session)?, observer: (any AgentObserver)?) -> AsyncThrowingStream<AgentEvent, Error>

    /// Cancels any ongoing execution.
    func cancel() async

    /// Executes the agent and returns a detailed response with tracking ID.
    ///
    /// This method provides enhanced response tracking capabilities compared to
    /// the standard `run()` method. The returned `AgentResponse` includes:
    /// - A unique response ID for conversation continuation
    /// - Detailed tool call records with timing information
    /// - Full metadata and token usage statistics
    ///
    /// - Parameters:
    ///   - input: The user's input/query.
    ///   - session: Optional session for conversation history management.
    ///   - observer: Optional observer for lifecycle callbacks.
    /// - Returns: An `AgentResponse` with unique ID and detailed metadata.
    /// - Throws: `AgentError` if execution fails, or `GuardrailError` if guardrails trigger.
    func runWithResponse(
        _ input: String,
        session: (any Session)?,
        observer: (any AgentObserver)?
    ) async throws -> AgentResponse

    /// Handles a handoff from another agent.
    ///
    /// The default implementation filters reserved keys from `request.context`
    /// (`auth`, `user_id`, `authorization`, `session`, `internal.` prefixes),
    /// writes `handoff_source` and optional `handoff_reason`, records
    /// execution, and calls ``run(_:session:observer:)``.
    ///
    /// - Parameters:
    ///   - request: The handoff request containing input and context.
    ///   - context: The shared orchestration context.
    ///   - session: Optional nested conversation history for `.nested` /
    ///     `.summarized` handoff history.
    ///   - observer: Optional observer for lifecycle callbacks.
    /// - Returns: The result of handling the handoff.
    /// - Throws: `AgentError` if execution fails.
    func handleHandoff(
        _ request: HandoffRequest,
        context: AgentContext,
        session: (any Session)?,
        observer: (any AgentObserver)?
    ) async throws -> AgentResult
}

// MARK: - Agent Protocol Extensions

public extension AgentRuntime {
    /// Default name derived from configuration.
    nonisolated var name: String { configuration.name }

    /// Default memory implementation (none).
    nonisolated var memory: (any Memory)? { nil }

    /// Default inference provider (none, uses Foundation Models).
    nonisolated var inferenceProvider: (any InferenceProvider)? { nil }

    /// Default tracer implementation (none).
    nonisolated var tracer: (any Tracer)? { nil }

    /// Default input guardrails (none).
    nonisolated var inputGuardrails: [any InputGuardrail] { [] }

    /// Default output guardrails (none).
    nonisolated var outputGuardrails: [any OutputGuardrail] { [] }

    /// Default handoffs (none).
    nonisolated var handoffs: [AnyHandoffConfiguration] { [] }

    /// Default handoff handling shared by coordinator and in-loop dispatch.
    ///
    /// Merges filtered `request.context`, records provenance, then runs the
    /// agent with the supplied session and observer.
    func handleHandoff(
        _ request: HandoffRequest,
        context: AgentContext,
        session: (any Session)?,
        observer: (any AgentObserver)?
    ) async throws -> AgentResult {
        for (key, value) in HandoffContextFilter.allowedValues(request.context) {
            await context.set(key, value: value)
        }

        await context.set(
            "handoff_source",
            value: .string(request.sourceAgentName)
        )

        if let reason = request.reason {
            await context.set("handoff_reason", value: .string(reason))
        }

        await context.recordExecution(agentName: request.targetAgentName)
        return try await run(request.input, session: session, observer: observer)
    }
}

// MARK: - Agent Convenience Extensions

public extension AgentRuntime {
    /// Convenience method for running without a session.
    func run(_ input: String, observer: (any AgentObserver)? = nil) async throws -> AgentResult {
        try await run(input, session: nil, observer: observer)
    }

    /// Convenience method for streaming without a session.
    nonisolated func stream(
        _ input: String,
        observer: (any AgentObserver)? = nil
    ) -> AsyncThrowingStream<AgentEvent, Error> {
        stream(input, session: nil, observer: observer)
    }
}

// MARK: - Agent runWithResponse Extensions

public extension AgentRuntime {
    /// Default implementation of `runWithResponse` using `run()`.
    ///
    /// This creates an `AgentResponse` from the `AgentResult`, generating a unique
    /// response ID and converting tool results to `ToolCallRecord` format.
    func runWithResponse(
        _ input: String,
        session: (any Session)? = nil,
        observer: (any AgentObserver)? = nil
    ) async throws -> AgentResponse {
        let result = try await run(input, session: session, observer: observer)
        return AgentResponseProjection.make(
            from: result,
            responseID: TurnEnvironment.live.newID(),
            agentName: configuration.name
        )
    }

    /// Convenience method for `runWithResponse` without a session.
    func runWithResponse(
        _ input: String,
        observer: (any AgentObserver)? = nil
    ) async throws -> AgentResponse {
        try await runWithResponse(input, session: nil, observer: observer)
    }
}

// MARK: - InferenceProvider

/// Protocol for inference providers.
///
/// Inference providers abstract the underlying language model, allowing
/// agents to work with different model backends (Foundation Models,
/// custom backends, or third-party SDKs).
///
public protocol InferenceProvider: Sendable {
    /// Advertised features. Callers read this bitset; they do not probe extra protocols.
    var capabilities: InferenceProviderCapabilities { get }

    /// Native prompt token counter for this backend, if any.
    ///
    /// Agent reads this property when wiring ``AgentEnvironment/promptTokenCounter``.
    /// The default is `nil`, which keeps the environment heuristic counter.
    var promptTokenCounter: (any PromptTokenCounter)? { get }

    /// Generates a response for the given prompt.
    ///
    /// Deprecated as the Agent seam. The protocol default wraps `prompt` as
    /// ``InferenceMessage/user(_:)``. Prefer ``generate(messages:options:)``.
    func generate(prompt: String, options: InferenceOptions) async throws -> String

    /// Streams a response for the given prompt.
    ///
    /// Deprecated as the Agent seam. The protocol default wraps `prompt` as
    /// ``InferenceMessage/user(_:)``. Prefer ``stream(messages:options:)``.
    func stream(prompt: String, options: InferenceOptions) -> AsyncThrowingStream<String, Error>

    /// Generates a response with potential tool calls from a flattened prompt.
    ///
    /// Deprecated as the Agent seam. The protocol default wraps `prompt` as
    /// ``InferenceMessage/user(_:)``. Prefer
    /// ``generateWithToolCalls(messages:tools:options:toolExecutor:)``.
    func generateWithToolCalls(
        prompt: String,
        tools: [ToolSchema],
        options: InferenceOptions
    ) async throws -> InferenceResponse

    /// Streams text and tool-call updates from a flattened prompt.
    ///
    /// Deprecated as the Agent seam. Prefer ``streamWithToolCalls(messages:tools:options:)``.
    /// The protocol default generate-then-emits a finished turn. Override to stream
    /// partial tool-call assembly, and advertise
    /// ``InferenceProviderCapabilities/streamingToolCalls``.
    func streamWithToolCalls(
        prompt: String,
        tools: [ToolSchema],
        options: InferenceOptions
    ) -> AsyncThrowingStream<InferenceStreamUpdate, Error>

    /// Generates structured output from a flattened prompt.
    ///
    /// Deprecated as the Agent seam. Prefer
    /// ``generateStructured(messages:request:options:)``.
    func generateStructured(
        prompt: String,
        request: StructuredOutputRequest,
        options: InferenceOptions
    ) async throws -> StructuredOutputResult

    /// Generates a response from role-tagged conversation messages.
    func generate(messages: [InferenceMessage], options: InferenceOptions) async throws -> String

    /// Streams a response from role-tagged conversation messages.
    func stream(
        messages: [InferenceMessage],
        options: InferenceOptions
    ) -> AsyncThrowingStream<String, Error>

    /// Generates a response with potential tool calls from role-tagged messages.
    ///
    /// The protocol default emulates tool calling via
    /// ``generate(messages:options:)``. Adapters with native tool calling
    /// override this method. If the native path is the four-argument method,
    /// forward this overload to it — otherwise three-argument callers hit
    /// emulation. Do not implement this default by calling the four-argument
    /// overload; that pair recurses when neither is overridden.
    func generateWithToolCalls(
        messages: [InferenceMessage],
        tools: [ToolSchema],
        options: InferenceOptions
    ) async throws -> InferenceResponse

    /// Generates a response with potential tool calls, supplying tool execution
    /// for a provider-owned tool loop.
    ///
    /// Capture adapters ignore `toolExecutor`. An adapter that advertises
    /// ``InferenceProviderCapabilities/providerOwnedToolLoop`` must implement
    /// this overload and requires a non-nil executor. The protocol default
    /// throws ``AgentError/providerOwnedToolLoopRequiresExecutor`` when the
    /// bit is set, even if an executor was passed — override rather than
    /// forwarding to the three-argument method.
    func generateWithToolCalls(
        messages: [InferenceMessage],
        tools: [ToolSchema],
        options: InferenceOptions,
        toolExecutor: ToolCallExecutor?
    ) async throws -> InferenceResponse

    /// Streams text and tool-call updates from role-tagged messages.
    ///
    /// Implement this method to stream turns that can call tools, and advertise
    /// ``InferenceProviderCapabilities/streamingToolCalls``. The agent runs the
    /// tools and calls it again with their results. Send
    /// ``InferenceStreamUpdate/usage(_:)`` before
    /// ``InferenceStreamUpdate/toolCallsCompleted(_:)``.
    ///
    /// The protocol default calls
    /// ``streamWithToolCalls(messages:tools:options:toolExecutor:)``. A provider
    /// that implements neither sends the finished turn of
    /// ``generateWithToolCalls(messages:tools:options:toolExecutor:)`` in one piece.
    func streamWithToolCalls(
        messages: [InferenceMessage],
        tools: [ToolSchema],
        options: InferenceOptions
    ) -> AsyncThrowingStream<InferenceStreamUpdate, Error>

    /// Streams text and tool-call updates, supplying tool execution for a
    /// provider-owned tool loop.
    ///
    /// Without an executor, the protocol default calls
    /// ``streamWithToolCalls(messages:tools:options:)``.
    ///
    /// Same contract as
    /// ``generateWithToolCalls(messages:tools:options:toolExecutor:)``.
    func streamWithToolCalls(
        messages: [InferenceMessage],
        tools: [ToolSchema],
        options: InferenceOptions,
        toolExecutor: ToolCallExecutor?
    ) -> AsyncThrowingStream<InferenceStreamUpdate, Error>

    /// Generates structured output from role-tagged messages.
    func generateStructured(
        messages: [InferenceMessage],
        request: StructuredOutputRequest,
        options: InferenceOptions
    ) async throws -> StructuredOutputResult
}

// MARK: - InferenceOptions

/// Options for inference generation.
///
/// Customize model behavior including temperature, token limits,
/// and stop sequences. Supports fluent builder pattern for easy configuration.
///
/// Example:
/// ```swift
/// let options = InferenceOptions.default
///     .temperature(0.7)
///     .maxTokens(2000)
///     .stopSequences("END", "STOP")
/// ```
public struct InferenceOptions: Sendable, Equatable {
    /// Default inference options.
    public static let `default` = InferenceOptions()

    // MARK: - Preset Configurations

    /// Creative preset with high temperature for diverse outputs.
    public static var creative: InferenceOptions {
        InferenceOptions(temperature: 1.2, topP: 0.95)
    }

    /// Precise preset with low temperature for deterministic outputs.
    public static var precise: InferenceOptions {
        InferenceOptions(temperature: 0.2, topP: 0.9)
    }

    /// Balanced preset for general use.
    public static var balanced: InferenceOptions {
        InferenceOptions(temperature: 0.7, topP: 0.9)
    }

    /// Code generation preset optimized for programming tasks.
    public static var codeGeneration: InferenceOptions {
        InferenceOptions(
            temperature: 0.1,
            maxTokens: 4000,
            stopSequences: ["```", "###"],
            topP: 0.95
        )
    }

    /// Chat preset optimized for conversational interactions.
    public static var chat: InferenceOptions {
        InferenceOptions(temperature: 0.8, topP: 0.9, presencePenalty: 0.6)
    }

    /// Temperature for generation (0.0 = deterministic, 2.0 = creative).
    public var temperature: Double

    /// Maximum tokens to generate.
    public var maxTokens: Int?

    /// Sequences that will stop generation.
    public var stopSequences: [String]

    /// Top-p (nucleus) sampling parameter.
    public var topP: Double?

    /// Top-k sampling parameter.
    public var topK: Int?

    /// Presence penalty for reducing repetition.
    public var presencePenalty: Double?

    /// Frequency penalty for reducing repetition.
    public var frequencyPenalty: Double?

    /// Controls how the model should choose tool usage when tools are provided.
    ///
    /// Providers that do not support tool choice may ignore this value.
    public var toolChoice: ToolChoice?

    /// Random seed for reproducible generation where supported by the provider.
    public var seed: Int?

    /// Whether parallel tool calls are allowed where supported by the provider.
    public var parallelToolCalls: Bool?

    /// Truncation strategy for oversized prompts where supported by the provider.
    public var truncation: TruncationStrategy?

    /// Verbosity preference where supported by the provider.
    public var verbosity: Verbosity?

    /// Provider-specific key/value options that should pass through untouched.
    public var providerSettings: [String: SendableValue]?

    /// Provider response identifier used to continue a prior conversation when supported.
    public var previousResponseId: String?

    /// Optional structured output contract for the request.
    public var structuredOutput: StructuredOutputRequest?

    /// Configuration for extended thinking / reasoning mode (OpenAI o-series,
    /// OpenRouter `:thinking`, etc.). Without this, reasoning models can run
    /// unbounded — see one-fhx.
    public var reasoning: ReasoningConfig?

    /// Conversation key for a provider-owned tool loop session store.
    ///
    /// Agent sets this from the run's Session id, or a fresh identifier when
    /// the run has no Session. Capture adapters ignore it. Direct callers of
    /// an owned-loop adapter should set this so native sessions are not shared
    /// across unrelated conversations.
    public var conversationId: String?

    /// Creates inference options.
    /// - Parameters:
    ///   - temperature: Generation temperature. Default: 1.0
    ///   - maxTokens: Maximum tokens. Default: nil
    ///   - stopSequences: Stop sequences. Default: []
    ///   - topP: Top-p sampling. Default: nil
    ///   - topK: Top-k sampling. Default: nil
    ///   - presencePenalty: Presence penalty. Default: nil
    ///   - frequencyPenalty: Frequency penalty. Default: nil
    ///   - toolChoice: Tool choice control. Default: nil
    ///   - seed: Deterministic seed. Default: nil
    ///   - parallelToolCalls: Allow parallel tool calls. Default: nil
    ///   - truncation: Truncation strategy. Default: nil
    ///   - verbosity: Verbosity preference. Default: nil
    ///   - providerSettings: Provider-specific pass-through settings. Default: nil
    ///   - previousResponseId: Previous response identifier for conversation continuation. Default: nil
    ///   - reasoning: Reasoning configuration for thinking-capable models. Default: nil
    public init(
        temperature: Double = 1.0,
        maxTokens: Int? = nil,
        stopSequences: [String] = [],
        topP: Double? = nil,
        topK: Int? = nil,
        presencePenalty: Double? = nil,
        frequencyPenalty: Double? = nil,
        toolChoice: ToolChoice? = nil,
        seed: Int? = nil,
        parallelToolCalls: Bool? = nil,
        truncation: TruncationStrategy? = nil,
        verbosity: Verbosity? = nil,
        providerSettings: [String: SendableValue]? = nil,
        previousResponseId: String? = nil,
        structuredOutput: StructuredOutputRequest? = nil,
        reasoning: ReasoningConfig? = nil
    ) {
        self.temperature = temperature
        self.maxTokens = maxTokens
        self.stopSequences = stopSequences
        self.topP = topP
        self.topK = topK
        self.presencePenalty = presencePenalty
        self.frequencyPenalty = frequencyPenalty
        self.toolChoice = toolChoice
        self.seed = seed
        self.parallelToolCalls = parallelToolCalls
        self.truncation = truncation
        self.verbosity = verbosity
        self.providerSettings = providerSettings
        self.previousResponseId = previousResponseId
        self.structuredOutput = structuredOutput
        self.reasoning = reasoning
        self.conversationId = nil
    }

    // MARK: - Fluent Builders

    @discardableResult
    public func temperature(_ value: Double) -> Self {
        var copy = self
        copy.temperature = value
        return copy
    }

    @discardableResult
    public func maxTokens(_ value: Int?) -> Self {
        var copy = self
        copy.maxTokens = value
        return copy
    }

    @discardableResult
    public func stopSequences(_ value: [String]) -> Self {
        var copy = self
        copy.stopSequences = value
        return copy
    }

    @discardableResult
    public func topP(_ value: Double?) -> Self {
        var copy = self
        copy.topP = value
        return copy
    }

    @discardableResult
    public func topK(_ value: Int?) -> Self {
        var copy = self
        copy.topK = value
        return copy
    }

    @discardableResult
    public func presencePenalty(_ value: Double?) -> Self {
        var copy = self
        copy.presencePenalty = value
        return copy
    }

    @discardableResult
    public func frequencyPenalty(_ value: Double?) -> Self {
        var copy = self
        copy.frequencyPenalty = value
        return copy
    }

    @discardableResult
    public func toolChoice(_ value: ToolChoice?) -> Self {
        var copy = self
        copy.toolChoice = value
        return copy
    }

    @discardableResult
    public func seed(_ value: Int?) -> Self {
        var copy = self
        copy.seed = value
        return copy
    }

    @discardableResult
    public func parallelToolCalls(_ value: Bool?) -> Self {
        var copy = self
        copy.parallelToolCalls = value
        return copy
    }

    @discardableResult
    public func truncation(_ value: TruncationStrategy?) -> Self {
        var copy = self
        copy.truncation = value
        return copy
    }

    @discardableResult
    public func verbosity(_ value: Verbosity?) -> Self {
        var copy = self
        copy.verbosity = value
        return copy
    }

    @discardableResult
    public func providerSettings(_ value: [String: SendableValue]?) -> Self {
        var copy = self
        copy.providerSettings = value
        return copy
    }

    @discardableResult
    public func previousResponseId(_ value: String?) -> Self {
        var copy = self
        copy.previousResponseId = value
        return copy
    }

    /// Sets the conversation key for a provider-owned tool loop session store.
    @discardableResult
    public func conversationId(_ value: String?) -> Self {
        var copy = self
        copy.conversationId = value
        return copy
    }

    @discardableResult
    public func structuredOutput(_ value: StructuredOutputRequest?) -> Self {
        var copy = self
        copy.structuredOutput = value
        return copy
    }

    @discardableResult
    public func reasoning(_ value: ReasoningConfig?) -> Self {
        var copy = self
        copy.reasoning = value
        return copy
    }

    // MARK: - Special Builder Methods

    /// Sets the stop sequences from variadic arguments.
    /// - Parameter sequences: Sequences that stop generation.
    /// - Returns: A modified options instance.
    public func stopSequences(_ sequences: String...) -> InferenceOptions {
        var copy = self
        copy.stopSequences = sequences
        return copy
    }

    /// Adds a single stop sequence.
    /// - Parameter sequence: The sequence to add.
    /// - Returns: A modified options instance.
    public func addStopSequence(_ sequence: String) -> InferenceOptions {
        var copy = self
        copy.stopSequences.append(sequence)
        return copy
    }

    /// Clears all stop sequences.
    /// - Returns: A modified options instance.
    public func clearStopSequences() -> InferenceOptions {
        var copy = self
        copy.stopSequences = []
        return copy
    }

    /// Creates a copy with custom modifications.
    /// - Parameter modifications: A closure that modifies the options.
    /// - Returns: A modified options instance.
    public func with(_ modifications: (inout InferenceOptions) -> Void) -> InferenceOptions {
        var copy = self
        modifications(&copy)
        return copy
    }
}

// MARK: - InferenceResponse

/// Response from an inference provider that may include tool calls.
///
/// This captures the model's output which can be either direct text
/// content, a request to call tools, or both.
public struct InferenceResponse: Sendable, Equatable {
    /// Why generation stopped.
    public enum FinishReason: String, Sendable, Codable {
        /// Generation completed normally.
        case completed
        /// Model requested tool calls.
        case toolCall
        /// Hit maximum token limit.
        case maxTokens
        /// Content was filtered.
        case contentFilter
        /// Generation was cancelled.
        case cancelled
    }

    /// A parsed tool call from the model's response.
    public struct ParsedToolCall: Sendable, Equatable {
        /// Unique identifier for this tool call (required for multi-turn tool conversations).
        public let id: String?

        /// The name of the tool to call.
        public let name: String

        /// The arguments for the tool.
        public let arguments: [String: SendableValue]

        /// Provider thought signature (Gemini thinking models). Echoed back verbatim.
        public let thoughtSignature: String?

        /// Why this call can't be run, or `nil` when it can.
        ///
        /// A provider sets this when the reply was cut off or the arguments
        /// weren't valid JSON. ``Agent`` never runs such a call. It sends this
        /// text back to the model as the tool's result, so the model can try again.
        public let invalidReason: String?

        /// Creates a parsed tool call.
        /// - Parameters:
        ///   - id: Unique identifier for the tool call. Default: nil
        ///   - name: The tool name.
        ///   - arguments: The tool arguments.
        ///   - thoughtSignature: Provider thought signature. Default: nil
        ///   - invalidReason: Why the call can't be run. Default: nil
        public init(
            id: String? = nil,
            name: String,
            arguments: [String: SendableValue],
            thoughtSignature: String? = nil,
            invalidReason: String? = nil
        ) {
            self.id = id
            self.name = name
            self.arguments = arguments
            self.thoughtSignature = thoughtSignature
            self.invalidReason = invalidReason
        }

        /// The same call, marked as not runnable because the reply was cut off.
        ///
        /// The arguments can parse and still be incomplete, so none are kept.
        var cutOff: ParsedToolCall {
            ParsedToolCall(
                id: id,
                name: name,
                arguments: [:],
                thoughtSignature: thoughtSignature,
                invalidReason: "The reply reached the output token limit before this call was complete, "
                    + "so the tool was not run. Call it again with shorter arguments."
            )
        }
    }

    /// The text content of the response, if any.
    public let content: String?

    /// Tool calls requested by the model.
    public let toolCalls: [ParsedToolCall]

    /// The reason generation finished.
    public let finishReason: FinishReason

    /// Token usage statistics, if available.
    public let usage: TokenUsage?

    /// Inner transcript of a finished provider-owned tool loop.
    ///
    /// Empty when the adapter only returned text or tool-call requests. Agent
    /// maps these ``InferenceMessage`` values onto Session instead of
    /// synthesizing a single assistant turn.
    public let transcriptMessages: [InferenceMessage]

    /// Whether this response includes tool calls.
    public var hasToolCalls: Bool {
        !toolCalls.isEmpty
    }

    /// Creates an inference response.
    /// - Parameters:
    ///   - content: Text content. Default: nil
    ///   - toolCalls: Tool calls. Default: []
    ///   - finishReason: Finish reason. Default: .completed
    ///   - usage: Token usage statistics. Default: nil
    ///   - transcriptMessages: Provider-owned turn transcript. Default: []
    public init(
        content: String? = nil,
        toolCalls: [ParsedToolCall] = [],
        finishReason: FinishReason = .completed,
        usage: TokenUsage? = nil,
        transcriptMessages: [InferenceMessage] = []
    ) {
        self.content = content
        self.toolCalls = toolCalls
        self.finishReason = finishReason
        self.usage = usage
        self.transcriptMessages = transcriptMessages
    }
}
