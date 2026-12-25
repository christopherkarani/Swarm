// FailoverProvider.swift
// Swarm Framework
//
// Ordered provider failover for inference resilience.

import Foundation

/// An inference provider that fails over across an ordered chain.
///
/// `FailoverProvider` tries `primary` first, then each provider in
/// `fallbacks` in order, advancing only when the failure passes
/// `shouldFailover` (default: ``InferenceRetryability/isRetryable(_:)``).
/// Permanent failures — bad credentials, invalid input, guardrail
/// rejections — rethrow immediately without touching the next provider,
/// because repeating the same request elsewhere cannot help. Cancelled
/// tasks never advance, even under a custom `shouldFailover`.
///
/// A provider that runs tools itself also never fails over after it started
/// one: the next provider gets the original messages and could repeat the
/// tool's side effects.
///
/// When every provider fails, the **last** error rethrows, preserving its
/// type and retryability for upstream handling — for example, an
/// ``Agent``-level ``RetryPolicy`` that retries the whole chain after a
/// backoff.
///
/// Only the core message-based methods fail over directly; prompt,
/// streaming, and prompt-structured variants inherit failover through the
/// ``InferenceProvider`` protocol defaults, which funnel into them.
///
/// ## Example
///
/// ```swift
/// let provider = FailoverProvider(
///     primary: groqProvider,
///     fallbacks: [geminiProvider],
///     onFailover: { index, error in
///         print("provider \(index) failed (\(error)); trying next")
///     }
/// )
/// let agent = try Agent("Be concise.", inferenceProvider: provider)
/// ```
public struct FailoverProvider: InferenceProvider, Sendable {
    /// The provider tried first.
    public let primary: any InferenceProvider

    /// Providers tried in order after `primary` fails retryably.
    public let fallbacks: [any InferenceProvider]

    /// Decides whether a failure advances to the next provider.
    ///
    /// Default: ``InferenceRetryability/isRetryable(_:)``. A custom
    /// predicate may widen failover, but cancelled tasks and failures after a
    /// tool ran still rethrow immediately and never advance.
    public let shouldFailover: @Sendable (Error) -> Bool

    /// Called before advancing past a failed provider.
    ///
    /// Receives the failed provider's index (`0` is `primary`) and the
    /// error that triggered the advance.
    public let onFailover: (@Sendable (Int, Error) async -> Void)?

    /// Advertised features of `primary`, except for promises that every provider
    /// in the chain must keep.
    ///
    /// ``InferenceProviderCapabilities/privateInference`` is reported only when
    /// `primary` and all `fallbacks` have it. An on-device provider with a cloud
    /// fallback is not private, so an agent with `privacyRequired` refuses it.
    /// Fallbacks should satisfy the other capabilities of `primary`.
    public var capabilities: InferenceProviderCapabilities {
        let sharedPromises: InferenceProviderCapabilities = [.privateInference, .emptyToolLists]
        return fallbacks.reduce(primary.capabilities) { capabilities, fallback in
            capabilities.subtracting(sharedPromises.subtracting(fallback.capabilities))
        }
    }

    /// Token counter of `primary`, when it has one.
    public var promptTokenCounter: (any PromptTokenCounter)? {
        primary.promptTokenCounter
    }

    /// Creates a failover chain.
    ///
    /// - Parameters:
    ///   - primary: The provider tried first.
    ///   - fallbacks: Providers tried in order after retryable failures. Default: `[]`.
    ///   - shouldFailover: Failover gate. Default: ``InferenceRetryability/isRetryable(_:)``.
    ///   - onFailover: Optional callback invoked before each advance.
    public init(
        primary: any InferenceProvider,
        fallbacks: [any InferenceProvider] = [],
        shouldFailover: @escaping @Sendable (Error) -> Bool = InferenceRetryability.isRetryable,
        onFailover: (@Sendable (Int, Error) async -> Void)? = nil
    ) {
        self.primary = primary
        self.fallbacks = fallbacks
        self.shouldFailover = shouldFailover
        self.onFailover = onFailover
    }

    /// Generates text, failing over across the chain on retryable errors.
    public func generate(messages: [InferenceMessage], options: InferenceOptions) async throws -> String {
        try await attempt {
            try await $0.generate(messages: messages, options: options)
        }
    }

    /// Generates with tool calls, failing over across the chain on retryable errors.
    public func generateWithToolCalls(
        messages: [InferenceMessage],
        tools: [ToolSchema],
        options: InferenceOptions
    ) async throws -> InferenceResponse {
        try await attempt {
            try await $0.generateWithToolCalls(messages: messages, tools: tools, options: options)
        }
    }

    /// Generates with tool calls and an executor, failing over across the chain on retryable errors.
    ///
    /// Once a provider has started a tool through `toolExecutor`, its failure
    /// rethrows instead.
    public func generateWithToolCalls(
        messages: [InferenceMessage],
        tools: [ToolSchema],
        options: InferenceOptions,
        toolExecutor: ToolCallExecutor?
    ) async throws -> InferenceResponse {
        let toolUse = ToolUseFlag()
        let recordingExecutor = toolExecutor.map { executor in
            ToolCallExecutor { name, arguments in
                await toolUse.set()
                return try await executor.executeTool(named: name, arguments: arguments)
            }
        }
        return try await attempt(toolUse: toolUse) {
            try await $0.generateWithToolCalls(
                messages: messages,
                tools: tools,
                options: options,
                toolExecutor: recordingExecutor
            )
        }
    }

    /// Generates structured output natively per provider, failing over across the chain.
    ///
    /// Each provider's native implementation runs (no prompt fallback),
    /// so native JSON-schema support survives failover.
    public func generateStructured(
        messages: [InferenceMessage],
        request: StructuredOutputRequest,
        options: InferenceOptions
    ) async throws -> StructuredOutputResult {
        try await attempt {
            try await $0.generateStructured(messages: messages, request: request, options: options)
        }
    }

    /// Runs one operation against each provider in order until one succeeds.
    private func attempt<T: Sendable>(
        toolUse: ToolUseFlag? = nil,
        _ operation: @Sendable (any InferenceProvider) async throws -> T
    ) async throws -> T {
        let chain = [primary] + fallbacks
        var lastError: Error?
        for (index, provider) in chain.enumerated() {
            do {
                return try await operation(provider)
            } catch {
                lastError = error
                if error is CancellationError || Task.isCancelled {
                    throw error
                }
                if await toolUse?.isSet == true {
                    throw error
                }
                let isLast = index == chain.count - 1
                guard !isLast, shouldFailover(error) else {
                    throw error
                }
                await onFailover?(index, error)
            }
        }
        throw lastError ?? AgentError.internalError(reason: "FailoverProvider has no providers")
    }
}

/// Whether a provider started a tool during a failover attempt.
private actor ToolUseFlag {
    private(set) var isSet = false

    func set() {
        isSet = true
    }
}
