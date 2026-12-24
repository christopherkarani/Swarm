// Agent+Resilience.swift
// Swarm Framework
//
// Wraps provider inference with rate limiting, circuit breaking, and retry.

import Foundation

/// When the agent run that made the current provider call must be finished.
///
/// Providers read it to let a request last as long as the run may.
enum InferenceDeadline {
    @TaskLocal static var current: ContinuousClock.Instant?
}

extension Agent {
    /// Executes a provider inference call under the configured resilience policies.
    ///
    /// Always bounded by the remaining ``AgentConfiguration/timeout``. When no
    /// resilience policies are active, this is equivalent to
    /// ``executeWithinRemainingTimeout(startTime:operation:)``.
    ///
    /// - Parameters:
    ///   - startTime: Run start used to compute remaining timeout.
    ///   - observer: Optional observer; retries fire ``AgentObserver/onInferenceRetry(context:agent:attempt:error:)``.
    ///   - tracing: Optional tracing helper; retries emit a `.metric` trace event.
    ///   - retryPolicy: Override for this call. Pass ``RetryPolicy/noRetry`` to skip
    ///     retry while still honoring limiter and breaker (Foundation Models native
    ///     session turns that execute tools inside Apple's loop). `nil` uses
    ///     ``ResilienceConfiguration/retryPolicy``.
    ///   - operation: The inference call.
    func executeProviderInference<T: Sendable>(
        startTime: ContinuousClock.Instant,
        observer: (any AgentObserver)?,
        tracing: TracingHelper?,
        retryPolicy: RetryPolicy? = nil,
        executionGate: ProviderOwnedLoopGate? = nil,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let policy = retryPolicy ?? configuration.resilience.retryPolicy
        let waited = ToolApprovalScope.current.clock?.waited ?? .zero
        let deadline = startTime + configuration.timeout + waited
        return try await executeWithinRemainingTimeout(startTime: startTime, executionGate: executionGate) {
            try await InferenceDeadline.$current.withValue(deadline) {
                try await self.performResilientInference(
                    retryPolicy: policy,
                    observer: observer,
                    tracing: tracing,
                    operation: operation
                )
            }
        }
    }

    private func performResilientInference<T: Sendable>(
        retryPolicy: RetryPolicy,
        observer: (any AgentObserver)?,
        tracing: TracingHelper?,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        if inferenceRateLimiter == nil,
           inferenceCircuitBreaker == nil,
           retryPolicy.maxAttempts == 1 {
            return try await operation()
        }

        let agent: any AgentRuntime = self
        let invoke: @Sendable () async throws -> T = {
            try await Self.invokeWithRetry(
                policy: retryPolicy,
                agent: agent,
                observer: observer,
                tracing: tracing,
                operation: operation
            )
        }

        if let limiter = inferenceRateLimiter {
            try await limiter.acquire()
        }

        if let breaker = inferenceCircuitBreaker {
            return try await breaker.execute(invoke)
        }

        return try await invoke()
    }

    private static func invokeWithRetry<T: Sendable>(
        policy: RetryPolicy,
        agent: any AgentRuntime,
        observer: (any AgentObserver)?,
        tracing: TracingHelper?,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        // `maxAttempts` counts total attempts including the initial attempt:
        // 1 means no retries. Invalid budgets (< 1) fall through to
        // `RetryPolicy.execute`, which throws `invalidMaxAttempts`.
        guard policy.maxAttempts > 1 else {
            if policy.maxAttempts == 1 {
                return try await operation()
            }
            let invalidPolicy = RetryPolicy(
                maxAttempts: policy.maxAttempts,
                backoff: policy.backoff,
                shouldRetry: policy.shouldRetry,
                onRetry: policy.onRetry
            )
            return try await invalidPolicy.execute(operation)
        }

        let retryPolicy = RetryPolicy(
            maxAttempts: policy.maxAttempts,
            backoff: policy.backoff,
            shouldRetry: { error in
                InferenceRetryability.isRetryable(error) && policy.shouldRetry(error)
            },
            onRetry: { attempt, error in
                await policy.onRetry?(attempt, error)
                // The tracer logs the retry too, without the provider's text.
                Log.agents.debug(
                    "Inference retry attempt \(attempt): \(TraceRedactor().redact(error.localizedDescription))"
                )
                await observer?.onInferenceRetry(
                    context: nil,
                    agent: agent,
                    attempt: attempt,
                    error: error
                )
                await tracing?.traceInferenceRetry(attempt: attempt, error: error)
            }
        )

        // The app needs the provider's own error, such as `rateLimitExceeded`
        // with its `retryAfter`, not a description of it.
        return try await retryPolicy.execute(operation) { _, lastError in lastError }
    }
}
