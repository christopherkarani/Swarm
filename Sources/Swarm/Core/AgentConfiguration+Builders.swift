// AgentConfiguration+Builders.swift
// Swarm Framework
//
// Builder-style modifiers for AgentConfiguration.

import Foundation

// MARK: - Builder Modifier Methods

extension AgentConfiguration {
    // MARK: Identity

    /// Sets the name of the agent for identification and logging.
    @discardableResult public func name(_ value: String) -> AgentConfiguration {
        var copy = self
        copy.name = value
        return copy
    }

    // MARK: Iteration Limits

    /// Sets the maximum number of reasoning iterations before stopping.
    ///
    /// Prevents infinite loops by limiting how many times the agent can
    /// call tools and receive responses. When the limit is reached,
    /// ``AgentError/maxIterationsExceeded(iterations:)`` is thrown.
    @discardableResult public func maxIterations(_ value: Int) -> AgentConfiguration {
        var copy = self
        copy.maxIterations = value
        return copy
    }

    /// Sets the consecutive identical tool-call batches allowed before the run stops.
    ///
    /// Values below 2 coerce to 2.
    @discardableResult public func maxConsecutiveToolRepeats(_ value: Int) -> AgentConfiguration {
        var copy = self
        copy.maxConsecutiveToolRepeats = value
        return copy
    }

    /// Sets the maximum time allowed for the entire execution.
    ///
    /// If execution exceeds this duration, ``AgentError/executionTimeout``
    /// is thrown and the agent stops processing. This includes time spent
    /// on model inference and tool execution.
    @discardableResult public func timeout(_ value: Duration) -> AgentConfiguration {
        var copy = self
        copy.timeout = value
        return copy
    }

    // MARK: Model Settings

    /// Sets the temperature for model generation.
    ///
    /// Controls the randomness/creativity of the model's output:
    /// - `0.0`: Deterministic, always picks the most likely token
    /// - `0.7`: Balanced, some creativity while staying focused
    /// - `1.0`: Default, moderate creativity
    /// - `2.0`: Maximum creativity, more varied outputs
    ///
    /// Writes ``ModelSettings/temperature`` on ``modelSettings``; values are
    /// clamped to `0.0...2.0`, and NaN resets to the provider default.
    @discardableResult public func temperature(_ value: Double) -> AgentConfiguration {
        var copy = self
        copy.modelSettings.temperature = value
        return copy
    }

    /// Sets the maximum tokens to generate per response.
    ///
    /// Note: This limits output length, not the context window. For context
    /// management, see ``contextProfile(_:)``.
    ///
    /// Writes ``ModelSettings/maxTokens`` on ``modelSettings``.
    @discardableResult public func maxTokens(_ value: Int?) -> AgentConfiguration {
        var copy = self
        copy.modelSettings.maxTokens = value
        return copy
    }

    /// Sets the sequences that will stop generation when encountered.
    ///
    /// Writes ``ModelSettings/stopSequences`` on ``modelSettings``.
    @discardableResult public func stopSequences(_ value: [String]) -> AgentConfiguration {
        var copy = self
        copy.modelSettings.stopSequences = value
        return copy
    }

    /// Replaces the model settings used for every inference call.
    ///
    /// ``modelSettings`` is the single source for sampling parameters. Non-`nil`
    /// `temperature`, `maxTokens`, and `stopSequences` in `value` win; `nil`
    /// ones keep whatever value ``modelSettings`` already holds, whether it was
    /// set by ``temperature(_:)``, ``maxTokens(_:)``, ``stopSequences(_:)``, or
    /// an earlier `modelSettings(_:)` call. Passing `ModelSettings()` therefore
    /// does not clear earlier sampling values. Every other field is replaced
    /// by `value`.
    ///
    /// ## Example
    /// ```swift
    /// let config = AgentConfiguration.default
    ///     .modelSettings(ModelSettings.creative
    ///         .toolChoice(.required)
    ///         .parallelToolCalls(true)
    ///     )
    /// ```
    @discardableResult public func modelSettings(_ value: ModelSettings) -> AgentConfiguration {
        var merged = value
        merged.temperature = value.temperature ?? modelSettings.temperature
        merged.maxTokens = value.maxTokens ?? modelSettings.maxTokens
        merged.stopSequences = value.stopSequences ?? modelSettings.stopSequences
        var copy = self
        copy.modelSettings = merged
        return copy
    }

    // MARK: Context Settings

    /// Sets the context budgeting profile for long-running workflows.
    @discardableResult public func contextProfile(_ value: ContextProfile) -> AgentConfiguration {
        var copy = self
        copy.contextProfile = value
        return copy
    }

    // MARK: Graph Runtime Settings

    /// Sets the inference routing policy hints.
    @discardableResult public func inferencePolicy(_ value: InferencePolicy?) -> AgentConfiguration {
        var copy = self
        copy.inferencePolicy = value
        return copy
    }

    // MARK: Behavior Settings

    /// Sets whether to stream responses as they're generated.
    @discardableResult public func enableStreaming(_ value: Bool) -> AgentConfiguration {
        var copy = self
        copy.enableStreaming = value
        return copy
    }

    /// Sets whether to include detailed tool call information in the result.
    ///
    /// When enabled, ``ToolCallDetail`` objects are included in the
    /// ``AgentResponse/toolCalls`` array, showing which tools were called,
    /// with what arguments, and their results.
    ///
    /// Default: true
    ///
    /// ## Example
    /// ```swift
    /// let config = AgentConfiguration.default
    ///     .includeToolCallDetails(true)
    /// ```
    ///
    /// - Parameter value: true to include tool call details
    /// - Returns: A new configuration with the updated setting
    /// - SeeAlso: ``includeToolCallDetails``, ``ToolCallDetail``
    @discardableResult public func includeToolCallDetails(_ value: Bool) -> AgentConfiguration {
        var copy = self
        copy.includeToolCallDetails = value
        return copy
    }

    /// Sets whether to stop execution after the first tool error.
    @discardableResult public func stopOnToolError(_ value: Bool) -> AgentConfiguration {
        var copy = self
        copy.stopOnToolError = value
        return copy
    }

    /// Sets whether to include the agent's reasoning in events.
    ///
    /// When enabled, the agent emits ``AgentEvent/reasoning(_:)`` events
    /// containing its chain-of-thought or reasoning process.
    ///
    /// Default: true
    ///
    /// ## Example
    /// ```swift
    /// let config = AgentConfiguration.default
    ///     .includeReasoning(true)
    /// ```
    ///
    /// - Parameter value: true to include reasoning events
    /// - Returns: A new configuration with the updated reasoning setting
    /// - SeeAlso: ``includeReasoning``, ``AgentEvent/reasoning(_:)``
    @discardableResult public func includeReasoning(_ value: Bool) -> AgentConfiguration {
        var copy = self
        copy.includeReasoning = value
        return copy
    }

    // MARK: Session Settings

    /// Sets the maximum number of session history messages to load.
    @discardableResult public func sessionHistoryLimit(_ value: Int?) -> AgentConfiguration {
        var copy = self
        copy.sessionHistoryLimit = value
        return copy
    }

    // MARK: Parallel Execution Settings

    /// Sets whether to execute multiple tool calls in parallel.
    @discardableResult public func parallelToolCalls(_ value: Bool) -> AgentConfiguration {
        var copy = self
        copy.parallelToolCalls = value
        return copy
    }

    /// Sets the maximum number of tool calls that run at the same time.
    /// - Parameter value: The cap. Values below 1 are coerced to 1.
    @discardableResult public func maxConcurrentToolCalls(_ value: Int) -> AgentConfiguration {
        var copy = self
        copy.maxConcurrentToolCalls = value
        return copy
    }

    // MARK: Response Tracking Settings

    /// Sets whether to automatically populate previous response ID.
    @discardableResult public func autoPreviousResponseId(_ value: Bool) -> AgentConfiguration {
        var copy = self
        copy.autoPreviousResponseId = value
        return copy
    }

    // MARK: Observability Settings

    /// Sets whether to enable default tracing when no explicit tracer is configured.
    @discardableResult public func defaultTracingEnabled(_ value: Bool) -> AgentConfiguration {
        var copy = self
        copy.defaultTracingEnabled = value
        return copy
    }

    /// Sets whether to auto-attach a ``MetricsCollector`` to the tracer chain.
    @discardableResult public func autoAttachMetricsCollector(_ value: Bool) -> AgentConfiguration {
        var copy = self
        copy.autoAttachMetricsCollector = value
        return copy
    }

    // MARK: Resilience Settings

    /// Sets retry, circuit-breaker, and rate-limit policies for provider inference.
    @discardableResult public func resilience(_ value: ResilienceConfiguration) -> AgentConfiguration {
        var copy = self
        copy.resilience = value
        return copy
    }
}
