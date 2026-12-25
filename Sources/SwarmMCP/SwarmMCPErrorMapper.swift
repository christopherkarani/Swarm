#if SWARM_MCP
import Foundation
import MCP
import Swarm

enum SwarmMCPCallToolOutcome {
    case success(CallTool.Result)
    case failure(CallTool.Result)
    case protocolError(MCP.MCPError)
}

enum SwarmMCPErrorMapper {
    static func mapCallToolError(
        _ error: Error,
        toolName: String,
        wrappedFailures: WrappedToolFailures
    ) -> SwarmMCPCallToolOutcome {
        if let mcpError = error as? MCP.MCPError {
            return .protocolError(mcpError)
        }

        if error is CancellationError {
            return .failure(
                callToolErrorResult(
                    code: "cancelled",
                    action: "retry_if_needed",
                    toolName: toolName,
                    message: "Tool execution was cancelled."
                )
            )
        }

        if let typedError = error as? SwarmMCPToolExecutionError {
            return mapTypedError(typedError, toolName: toolName)
        }

        if let workflowError = error as? WorkflowError {
            return mapWorkflowError(workflowError, toolName: toolName)
        }

        if let guardrailError = error as? GuardrailError {
            // A guardrail that crashed carries the text of the error it threw.
            if case .executionFailed = guardrailError {
                return opaqueFailure(error, toolName: toolName)
            }
            return .failure(
                callToolErrorResult(
                    code: "guardrail_blocked",
                    action: "revise_input_or_policy",
                    toolName: toolName,
                    message: guardrailError.localizedDescription
                )
            )
        }

        if let agentError = error as? AgentError {
            return mapAgentError(agentError, toolName: toolName, wrappedFailures: wrappedFailures)
        }

        return opaqueFailure(error, toolName: toolName)
    }

    static func mapToolResult(_ value: SendableValue) -> CallTool.Result {
        switch value {
        case let .string(stringValue):
            return CallTool.Result(content: [textContent(stringValue)], isError: false)
        case .null:
            return CallTool.Result(content: [textContent("null")], isError: false)
        case let .bool(boolValue):
            return CallTool.Result(content: [textContent(boolValue.description)], isError: false)
        case let .int(intValue):
            return CallTool.Result(content: [textContent(intValue.description)], isError: false)
        case let .double(doubleValue):
            return CallTool.Result(content: [textContent(doubleValue.description)], isError: false)
        case .array, .dictionary:
            let resultValue = SwarmMCPValueMapper.mcpValue(from: value)
            let jsonText = jsonText(from: resultValue) ?? "{}"
            let content: [MCP.Tool.Content] = [
                textContent(jsonText),
                .resource(
                    resource: .text(
                        jsonText,
                        uri: "swarm://mcp/tool-result",
                        mimeType: "application/json"
                    )
                ),
            ]
            return CallTool.Result(
                content: content,
                isError: false
            )
        }
    }

    private static func mapTypedError(
        _ error: SwarmMCPToolExecutionError,
        toolName: String
    ) -> SwarmMCPCallToolOutcome {
        switch error {
        case let .approvalRequired(prompt, reason, metadata):
            var details = SwarmMCPValueMapper.mcpValue(from: .dictionary(metadata)).objectValue ?? [:]
            details["prompt"] = .string(prompt)
            if let reason {
                details["reason"] = .string(reason)
            }
            return .failure(
                callToolErrorResult(
                    code: "approval_required",
                    action: "request_human_approval",
                    toolName: toolName,
                    message: "Tool execution requires approval.",
                    details: details
                )
            )
        case let .permissionDenied(reason, metadata):
            let details = SwarmMCPValueMapper.mcpValue(from: .dictionary(metadata)).objectValue ?? [:]
            return .failure(
                callToolErrorResult(
                    code: "permission_denied",
                    action: "adjust_permissions_or_policy",
                    toolName: toolName,
                    message: reason,
                    details: details
                )
            )
        }
    }

    private static func mapWorkflowError(
        _ error: WorkflowError,
        toolName: String
    ) -> SwarmMCPCallToolOutcome {
        switch error {
        case let .humanApprovalRejected(prompt, reason):
            return .failure(
                callToolErrorResult(
                    code: "approval_rejected",
                    action: "request_human_approval",
                    toolName: toolName,
                    message: "Human approval rejected tool execution.",
                    details: [
                        "prompt": .string(prompt),
                        "reason": .string(reason),
                    ]
                )
            )
        case let .humanApprovalTimeout(prompt):
            return .failure(
                callToolErrorResult(
                    code: "approval_timeout",
                    action: "request_human_approval",
                    toolName: toolName,
                    message: "Human approval timed out.",
                    details: ["prompt": .string(prompt)]
                )
            )
        case let .workflowInterrupted(reason):
            return .failure(
                callToolErrorResult(
                    code: "interrupted",
                    action: "resume_or_retry_workflow",
                    toolName: toolName,
                    message: "Workflow was interrupted.",
                    details: ["reason": .string(reason)]
                )
            )
        default:
            return opaqueFailure(error, toolName: toolName)
        }
    }

    private static func mapAgentError(
        _ error: AgentError,
        toolName: String,
        wrappedFailures: WrappedToolFailures
    ) -> SwarmMCPCallToolOutcome {
        switch error {
        case let .toolNotFound(name):
            return .protocolError(.methodNotFound("Unknown tool: \(name)"))
        case let .invalidToolArguments(_, reason):
            return .protocolError(.invalidParams(reason))
        case let .timeout(duration):
            let seconds = Double(duration.components.seconds)
                + Double(duration.components.attoseconds) / 1e18
            return .failure(
                callToolErrorResult(
                    code: "timeout",
                    action: "retry_or_increase_timeout",
                    toolName: toolName,
                    message: "Tool execution timed out.",
                    details: ["seconds": .double(seconds)]
                )
            )
        case .cancelled:
            return .failure(
                callToolErrorResult(
                    code: "cancelled",
                    action: "retry_if_needed",
                    toolName: toolName,
                    message: "Tool execution was cancelled."
                )
            )
        case let .toolFailure(_, message, cause):
            // A tool-authored message is meant for the caller; a bare cause and
            // the text the framework copied from a caught error are internal
            // detail and stay server-side.
            let isWrapped = wrappedFailures.contains(error)
            if isWrapped, let inner = cause as? AgentError, case .toolFailure = inner {
                // A nested agent wraps its tool's own failure once more.
                return mapAgentError(inner, toolName: toolName, wrappedFailures: wrappedFailures)
            }
            guard let message, !isWrapped else {
                return opaqueFailure(cause ?? error, toolName: toolName)
            }
            return .failure(
                callToolErrorResult(
                    code: "execution_failed",
                    action: "inspect_error_and_retry",
                    toolName: toolName,
                    message: message
                )
            )
        default:
            return opaqueFailure(error, toolName: toolName)
        }
    }

    /// Maps an error whose description is internal detail (paths, hosts,
    /// credentials). The remote client gets a generic message plus a
    /// correlation ID; the full error is logged server-side under that ID.
    private static func opaqueFailure(_ error: Error, toolName: String) -> SwarmMCPCallToolOutcome {
        let correlationID = UUID().uuidString
        Log.orchestration.error(
            "MCP tools/call failed",
            metadata: [
                "tool": "\(toolName)",
                "correlation_id": "\(correlationID)",
                "error_type": "\(String(reflecting: type(of: error)))",
                "error": "\(error.localizedDescription)",
            ]
        )
        return .failure(
            callToolErrorResult(
                code: "execution_failed",
                action: "inspect_error_and_retry",
                toolName: toolName,
                message: "Tool execution failed. Reference: \(correlationID).",
                details: ["correlationId": .string(correlationID)]
            )
        )
    }

    private static func callToolErrorResult(
        code: String,
        action: String,
        toolName: String,
        message: String,
        details: [String: Value] = [:]
    ) -> CallTool.Result {
        var metadata: [String: Value] = [
            "code": .string(code),
            "action": .string(action),
            "tool": .string(toolName),
            "message": .string(message),
        ]
        if !details.isEmpty {
            metadata["details"] = .object(details)
        }

        let metadataValue = Value.object(metadata)
        let metadataText = jsonText(from: metadataValue) ?? "{}"
        let content: [MCP.Tool.Content] = [
            textContent(message),
            .resource(
                resource: .text(
                    metadataText,
                    uri: "swarm://mcp/errors/\(code)",
                    mimeType: "application/json"
                )
            ),
        ]

        return CallTool.Result(
            content: content,
            isError: true
        )
    }

    private static func jsonText(from value: Value) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private static func textContent(_ text: String) -> MCP.Tool.Content {
        .text(text: text, annotations: nil, _meta: nil)
    }
}
#endif
