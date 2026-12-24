// ToolApproval.swift
// Swarm Framework
//
// Asks the app before a tool that needs approval runs.

import Foundation

/// The app's answer to a ``ToolApprovalRequest``.
public enum ToolApprovalDecision: Sendable, Equatable {
    /// Run the call.
    case approve

    /// Don't run the call.
    ///
    /// The model is told that the user declined, with the reason if there is
    /// one, and the agent's run continues. Streams get
    /// ``AgentEvent/Tool/denied(call:reason:)`` instead of a start and an end.
    case deny(reason: String? = nil)
}

/// A tool call that waits for the app's approval.
public struct ToolApprovalRequest: Sendable {
    /// The call, with the arguments the tool will receive.
    public let call: ToolCall

    /// The tool's description.
    public let toolDescription: String

    /// What the tool says it changes.
    public let sideEffectLevel: ToolSideEffectLevel

    /// The name of the agent that made the call.
    public let agentName: String

    /// Creates a request.
    public init(
        call: ToolCall,
        toolDescription: String,
        sideEffectLevel: ToolSideEffectLevel,
        agentName: String
    ) {
        self.call = call
        self.toolDescription = toolDescription
        self.sideEffectLevel = sideEffectLevel
        self.agentName = agentName
    }
}

/// Answers a ``ToolApprovalRequest``, usually by showing it to the user.
public typealias ToolApprovalHandler = @Sendable (ToolApprovalRequest) async -> ToolApprovalDecision

/// The answer to a denied call. Goes to the model as the call's result.
struct ToolCallDenied {
    let reason: String?

    var message: String {
        var text = "The user declined this call, so it did not run."
        if let reason, !reason.isEmpty {
            text += " Their reason: \(reason)"
        }
        return text + "\nDon't repeat it or do the same thing another way unless the user asks."
    }
}

/// Measures how long a run waited for approvals.
///
/// People take minutes to answer. That time doesn't count against
/// ``AgentConfiguration/timeout``.
final class ApprovalWaitClock: @unchecked Sendable {
    private let lock = NSLock()
    private var openWaits = 0
    private var waitingSince: ContinuousClock.Instant?
    private var finishedWaits: Duration = .zero

    func begin() {
        lock.lock()
        defer { lock.unlock() }
        openWaits += 1
        if openWaits == 1 {
            waitingSince = .now
        }
    }

    func end() {
        lock.lock()
        defer { lock.unlock() }
        openWaits -= 1
        if openWaits == 0, let start = waitingSince {
            finishedWaits += ContinuousClock.now - start
            waitingSince = nil
        }
    }

    /// Total waiting time so far, including a wait that is still open.
    var waited: Duration {
        lock.lock()
        defer { lock.unlock() }
        guard let waitingSince else { return finishedWaits }
        return finishedWaits + (ContinuousClock.now - waitingSince)
    }
}

/// Who answers approval requests in the current run.
///
/// An agent that runs inside another agent's tool inherits the outer handler
/// and stops the outer run's clock too.
struct ToolApprovalScope: Sendable {
    @TaskLocal static var current = ToolApprovalScope()

    private(set) var handler: ToolApprovalHandler?
    private var clocks: [ApprovalWaitClock] = []

    /// The clock of the innermost run.
    var clock: ApprovalWaitClock? { clocks.last }

    /// The scope for a run started inside this one.
    func entering(handler ownHandler: ToolApprovalHandler?) -> ToolApprovalScope {
        var scope = self
        scope.handler = ownHandler ?? handler
        scope.clocks.append(ApprovalWaitClock())
        return scope
    }

    /// Asks the app about `call` if its tool needs approval.
    ///
    /// - Returns: The denial, or `nil` when the call may run.
    /// - Throws: ``AgentError/toolApprovalUnavailable(toolName:)`` when nobody
    ///   can answer.
    func review(
        call: ToolCall,
        registry: ToolRegistry,
        agent: any AgentRuntime,
        context: AgentContext?,
        observer: (any AgentObserver)?
    ) async throws -> ToolCallDenied? {
        guard let tool = await registry.tool(named: call.toolName),
              tool.isEnabled,
              tool.executionSemantics.runtimePolicy().requiresApproval
        else { return nil }
        // The registry rejects a call with bad arguments, so don't ask about it.
        guard let arguments = try? tool.normalizeArguments(call.arguments) else { return nil }
        guard let handler else {
            throw AgentError.toolApprovalUnavailable(toolName: call.toolName)
        }

        let reviewed = ToolCall(
            id: call.id,
            providerCallId: call.providerCallId,
            toolName: call.toolName,
            arguments: arguments,
            timestamp: call.timestamp
        )
        await observer?.onToolApprovalRequested(context: context, agent: agent, call: reviewed)

        clocks.forEach { $0.begin() }
        let decision = await handler(ToolApprovalRequest(
            call: reviewed,
            toolDescription: tool.description,
            sideEffectLevel: tool.executionSemantics.sideEffectLevel,
            agentName: agent.name
        ))
        clocks.forEach { $0.end() }

        // The run may have been cancelled while the user was deciding.
        try Task.checkCancellation()
        return switch decision {
        case .approve: nil
        case .deny(let reason): ToolCallDenied(reason: reason)
        }
    }
}
