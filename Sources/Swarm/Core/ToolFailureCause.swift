// ToolFailureCause.swift
// Swarm Framework
//
// Single factory for turn-path tool-failure errors.

import Foundation

/// Maps turn-path tool failures to `AgentError` with a preserved cause.
///
/// Scope: the agent turn path only — the call sites that wrap a caught tool
/// error (or synthesize a message-only failure) while executing a turn:
/// `AgentTurnRunner` (single-call and batch throws), `ToolExecutionEngine`,
/// `ToolRegistry.execute`, `ToolExecutionResult.from`, the event-stream
/// observer, and output encoding in `AnyJSONToolAdapter`. These sites previously constructed
/// ``AgentError/toolFailure(toolName:message:cause:)`` inline; this factory
/// is their single mapping point so message derivation and cause preservation
/// stay consistent.
///
/// Out of scope — these origins construct `AgentError` directly and must not
/// route through this factory:
/// - Inference-path provider mapping (``AgentErrorCauseFactory`` plus the
///   Foundation Models / OpenAI-compatible cause tables).
/// - Individual tool implementations synthesizing their own failures
///   (for example web search and built-in tools).
/// - Legacy parallel-executor composite errors (`ParallelToolExecutor`).
/// - Provider-owned tool loops (`FoundationModelsNativeSession`) and the
///   internal graph runtime (`GraphAgent`).
///
/// The factory always wraps: an `AgentError` passed to
/// ``wrapped(toolName:error:)`` is preserved as `cause` inside a new
/// `toolFailure`. The engine seam relies on this nesting to keep both the
/// registry mapping and the original error reachable.
///
/// Cancellation is deliberately not special-cased here: turn-path failures
/// identify the failing tool, so the cause is always preserved, and direct
/// `ToolRegistry` callers already see raw cancellation via its pre-wrap
/// rethrow. Cooperative cancellation on the inference path maps to
/// `.cancelled` in ``AgentErrorCauseFactory`` instead.
enum ToolFailureCause: Sendable {
    /// Wraps a caught error, keeping the instance reachable as `cause`.
    ///
    /// - Parameters:
    ///   - toolName: The name of the tool that failed.
    ///   - error: The caught error; its localized description becomes the message.
    static func wrapped(toolName: String, error: any Error) -> AgentError {
        wrapped(toolName: toolName, message: error.localizedDescription, error: error)
    }

    /// Wraps a caught error under an explicit message, keeping the instance reachable as `cause`.
    ///
    /// Use this when the failure message is already fixed (for example, the
    /// transcript text derived from an Engine outcome) and must not be
    /// re-derived from the error.
    ///
    /// - Parameters:
    ///   - toolName: The name of the tool that failed.
    ///   - message: Human-readable summary of the failure.
    ///   - error: The caught error, preserved as `cause`.
    static func wrapped(toolName: String, message: String, error: any Error) -> AgentError {
        let failure = AgentError.toolFailure(toolName: toolName, message: message, cause: error)
        WrappedToolFailures.current?.record(failure)
        return failure
    }

    /// Synthesizes a message-only failure when no error instance exists.
    ///
    /// - Parameters:
    ///   - toolName: The name of the tool that failed.
    ///   - message: Human-readable summary of the failure.
    static func messageOnly(toolName: String, message: String) -> AgentError {
        .toolFailure(toolName: toolName, message: message, cause: nil)
    }
}

// MARK: - WrappedToolFailures

/// The failures that ``ToolFailureCause`` wrapped around a caught error during one tool call.
///
/// The message of a wrapped failure repeats the caught error's text, which can
/// hold paths, hosts, or credentials. An ``AgentError/toolFailure(toolName:message:cause:)``
/// that a tool throws itself has the same shape but a message meant for the
/// caller. A server that answers remote clients installs a collector around the
/// call to tell the two apart.
package final class WrappedToolFailures: @unchecked Sendable {
    /// The collector of the current tool call, if a caller installed one.
    @TaskLocal package static var current: WrappedToolFailures?

    private let lock = NSLock()
    private var failures: [AgentError] = []

    package init() {}

    /// Whether `error` was wrapped by the framework instead of thrown by a tool.
    package func contains(_ error: AgentError) -> Bool {
        lock.withLock { failures.contains(error) }
    }

    fileprivate func record(_ failure: AgentError) {
        lock.withLock { failures.append(failure) }
    }
}
