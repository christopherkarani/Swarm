// MockTool.swift
// SwarmTests
//
// Mock tool implementations for testing.

import Foundation
@testable import Swarm

// MARK: - MockTool

/// A configurable mock tool for testing.
///
/// Example:
/// ```swift
/// let tool = MockTool(
///     name: "weather",
///     result: .string("72°F and sunny")
/// )
/// let result = try await tool.execute(arguments: ["location": "NYC"])
/// ```
public struct MockTool: AnyJSONTool, Sendable {
    // MARK: Public

    public let name: String
    public let description: String
    public let parameters: [ToolParameter]
    public let inputGuardrails: [any ToolInputGuardrail]
    public let outputGuardrails: [any ToolOutputGuardrail]

    /// Creates a mock tool with a fixed result.
    public init(
        name: String = "mock_tool",
        description: String = "A mock tool for testing",
        parameters: [ToolParameter] = [],
        result: SendableValue = .string("mock result"),
        inputGuardrails: [any ToolInputGuardrail] = [],
        outputGuardrails: [any ToolOutputGuardrail] = []
    ) {
        self.name = name
        self.description = description
        self.parameters = parameters
        self.inputGuardrails = inputGuardrails
        self.outputGuardrails = outputGuardrails
        resultHandler = { _ in result }
    }

    /// Creates a mock tool with a custom handler.
    ///   - handler: The custom execution handler.
    ///   - inputGuardrails: Input guardrails for the tool.
    ///   - outputGuardrails: Output guardrails for the tool.
    public init(
        name: String,
        description: String = "A mock tool for testing",
        parameters: [ToolParameter] = [],
        inputGuardrails: [any ToolInputGuardrail] = [],
        outputGuardrails: [any ToolOutputGuardrail] = [],
        handler: @escaping @Sendable ([String: SendableValue]) async throws -> SendableValue
    ) {
        self.name = name
        self.description = description
        self.parameters = parameters
        self.inputGuardrails = inputGuardrails
        self.outputGuardrails = outputGuardrails
        resultHandler = handler
    }

    public func execute(arguments: [String: SendableValue]) async throws -> SendableValue {
        try await resultHandler(arguments)
    }

    // MARK: Private

    private let resultHandler: @Sendable ([String: SendableValue]) async throws -> SendableValue
}

// MARK: - FailingTool

/// A tool that throws an error when executed.
public struct FailingTool: AnyJSONTool, Sendable {
    public let name: String
    public let description: String
    public let parameters: [ToolParameter]

    /// Creates a tool that always fails.
    public init(
        name: String = "failing_tool"
    ) {
        self.name = name
        description = "A tool that always fails"
        parameters = []
    }

    public func execute(arguments _: [String: SendableValue]) async throws -> SendableValue {
        throw AgentError.toolFailure(toolName: "failing_tool", message: "Intentional failure", cause: nil)
    }
}

// MARK: - SpyTool

/// A spy tool that records all invocations.
public actor SpyTool: AnyJSONTool {
    // MARK: Public

    nonisolated public let name: String
    nonisolated public let description: String
    nonisolated public let parameters: [ToolParameter]

    /// The number of times the tool was called.
    public var callCount: Int {
        calls.count
    }

    /// The last call arguments, if any.
    public var lastCall: (arguments: [String: SendableValue], timestamp: Date)? {
        calls.last
    }

    /// Creates a spy tool.
    /// - Parameters:
    ///   - name: The tool name.
    ///   - result: The result to return.
    public init(
        name: String = "spy_tool",
        result: SendableValue = .string("spy result")
    ) {
        self.name = name
        description = "A spy tool that records calls"
        parameters = []
        self.result = result
    }

    public func execute(arguments: [String: SendableValue]) async throws -> SendableValue {
        calls.append((arguments, Date()))

        return result
    }

    /// Returns true if the tool was called with the given argument.
    public func wasCalledWith(argument key: String, value: SendableValue) -> Bool {
        calls.contains { call in
            call.arguments[key] == value
        }
    }

    // MARK: Private

    private var calls: [(arguments: [String: SendableValue], timestamp: Date)] = []
    private let result: SendableValue
}

// MARK: - EchoTool

/// A tool that returns the arguments it received (echo).
public struct EchoTool: AnyJSONTool, Sendable {
    public let name = "echo"
    public let description = "Returns the arguments it received"
    public let parameters: [ToolParameter] = [
        ToolParameter(name: "message", description: "Message to echo", type: .string, isRequired: false)
    ]
    public func execute(arguments: [String: SendableValue]) async throws -> SendableValue {
        .dictionary(arguments)
    }
}
