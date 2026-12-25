// ToolParameterTests.swift
// SwarmTests
//
// Comprehensive tests for ToolParameter, ToolParameter.ParameterType, ToolSchema, and tool protocol extensions

import Foundation
@testable import Swarm
import Testing

// MARK: - ParameterTypeTests

@Suite("ParameterType Tests")
struct ParameterTypeTests {
    @Test("Type descriptions", arguments: [
        (ToolParameter.ParameterType.string, "string"),
        (.int, "integer"),
        (.double, "number"),
        (.bool, "boolean"),
        (.array(elementType: .string), "array<string>"),
        (.array(elementType: .array(elementType: .int)), "array<array<integer>>"),
        (.object(properties: [ToolParameter(name: "field1", description: "First field", type: .string)]), "object"),
        (.oneOf(["option1"]), "oneOf(option1)"),
        (.oneOf(["celsius", "fahrenheit", "kelvin"]), "oneOf(celsius|fahrenheit|kelvin)"),
        (.any, "any"),
    ])
    func typeDescription(_ type: ToolParameter.ParameterType, _ expected: String) {
        #expect(type.description == expected)
    }
}

// MARK: - ToolProtocolExtensionTests

@Suite("Tool Protocol Extension Tests")
struct ToolProtocolExtensionTests {
    // MARK: - schema property

    @Test("Tool schema property creates ToolSchema")
    func toolSchemaProperty() {
        let tool = MockTool(
            name: "testTool",
            description: "A test tool",
            parameters: [
                ToolParameter(name: "param1", description: "First param", type: .string)
            ]
        )

        let schema = tool.schema

        #expect(schema.name == "testTool")
        #expect(schema.description == "A test tool")
        #expect(schema.parameters.count == 1)
        #expect(schema.parameters[0].name == "param1")
    }

    @Test("Typed tool adapter preserves execution semantics")
    func typedToolAdapterPreservesExecutionSemantics() {
        let adapter = SemanticTypedTool().asAnyJSONTool()
        let expected = ToolExecutionSemantics(
            sideEffectLevel: .readOnly,
            retryPolicy: .safe,
            approvalRequirement: .never,
            resultDurability: .artifactBacked
        )

        #expect(adapter.executionSemantics == expected)
        #expect(adapter.schema.executionSemantics == expected)
    }

    // MARK: - validateArguments

    @Test("validateArguments succeeds with all required parameters")
    func validateArgumentsSuccess() throws {
        let tool = MockTool(
            name: "weather",
            parameters: [
                ToolParameter(name: "location", description: "City name", type: .string, isRequired: true),
                ToolParameter(name: "units", description: "Units", type: .string, isRequired: false)
            ]
        )

        let arguments: [String: SendableValue] = [
            "location": .string("New York")
        ]

        // Should not throw
        try tool.validateArguments(arguments)
    }

    @Test("validateArguments succeeds with all parameters including optional")
    func validateArgumentsWithOptional() throws {
        let tool = MockTool(
            name: "weather",
            parameters: [
                ToolParameter(name: "location", description: "City name", type: .string, isRequired: true),
                ToolParameter(name: "units", description: "Units", type: .string, isRequired: false)
            ]
        )

        let arguments: [String: SendableValue] = [
            "location": .string("New York"),
            "units": .string("celsius")
        ]

        // Should not throw
        try tool.validateArguments(arguments)
    }

    @Test("validateArguments fails when required parameter is missing")
    func validateArgumentsMissingRequired() {
        let tool = MockTool(
            name: "weather",
            parameters: [
                ToolParameter(name: "location", description: "City name", type: .string, isRequired: true),
                ToolParameter(name: "units", description: "Units", type: .string, isRequired: false)
            ]
        )

        let arguments: [String: SendableValue] = [
            "units": .string("celsius")
        ]

        #expect(throws: AgentError.invalidToolArguments(
            toolName: "weather",
            reason: "Missing required parameter: location"
        )) {
            try tool.validateArguments(arguments)
        }
    }

    @Test("validateArguments succeeds with no required parameters")
    func validateArgumentsNoRequiredParams() throws {
        let tool = MockTool(
            name: "getCurrentTime",
            parameters: [
                ToolParameter(name: "format", description: "Time format", type: .string, isRequired: false)
            ]
        )

        let arguments: [String: SendableValue] = [:]

        // Should not throw
        try tool.validateArguments(arguments)
    }

    @Test("validateArguments rejects deeply nested arrays")
    func validateArgumentsRejectsDeeplyNestedArrays() {
        var type = ToolParameter.ParameterType.string
        var value = SendableValue.string("leaf")

        for _ in 0 ..< 60 {
            type = .array(elementType: type)
            value = .array([value])
        }

        let tool = MockTool(
            name: "deep_tool",
            parameters: [
                ToolParameter(name: "payload", description: "Nested payload", type: type)
            ]
        )

        #expect(throws: AgentError.self) {
            try tool.validateArguments(["payload": value])
        }
    }

    // MARK: - requiredString

    @Test("requiredString extracts string value")
    func requiredStringSuccess() throws {
        let tool = MockTool(name: "test")
        let arguments: [String: SendableValue] = [
            "location": .string("San Francisco")
        ]

        let value = try tool.requiredString("location", from: arguments)

        #expect(value == "San Francisco")
    }

    @Test("requiredString throws when parameter is missing")
    func requiredStringMissing() {
        let tool = MockTool(name: "test")
        let arguments: [String: SendableValue] = [:]

        #expect(throws: AgentError.invalidToolArguments(
            toolName: "test",
            reason: "Missing or invalid string parameter: location"
        )) {
            _ = try tool.requiredString("location", from: arguments)
        }
    }

    @Test("requiredString throws when parameter is wrong type")
    func requiredStringWrongType() {
        let tool = MockTool(name: "test")
        let arguments: [String: SendableValue] = [
            "count": .int(42)
        ]

        #expect(throws: AgentError.invalidToolArguments(
            toolName: "test",
            reason: "Missing or invalid string parameter: count"
        )) {
            _ = try tool.requiredString("count", from: arguments)
        }
    }

    // MARK: - optionalString

    @Test("optionalString returns string value when present")
    func optionalStringPresent() {
        let tool = MockTool(name: "test")
        let arguments: [String: SendableValue] = [
            "message": .string("Hello World")
        ]

        let value = tool.optionalString("message", from: arguments)

        #expect(value == "Hello World")
    }

    @Test("optionalString returns nil when parameter is missing")
    func optionalStringMissing() {
        let tool = MockTool(name: "test")
        let arguments: [String: SendableValue] = [:]

        let value = tool.optionalString("message", from: arguments)

        #expect(value == nil)
    }

    @Test("optionalString returns default value when parameter is missing")
    func optionalStringMissingWithDefault() {
        let tool = MockTool(name: "test")
        let arguments: [String: SendableValue] = [:]

        let value = tool.optionalString("units", from: arguments, default: "celsius")

        #expect(value == "celsius")
    }

    @Test("optionalString returns nil when parameter is wrong type")
    func optionalStringWrongType() {
        let tool = MockTool(name: "test")
        let arguments: [String: SendableValue] = [
            "count": .int(42)
        ]

        let value = tool.optionalString("count", from: arguments)

        #expect(value == nil)
    }

    @Test("optionalString returns default when parameter is wrong type")
    func optionalStringWrongTypeWithDefault() {
        let tool = MockTool(name: "test")
        let arguments: [String: SendableValue] = [
            "count": .int(42)
        ]

        let value = tool.optionalString("count", from: arguments, default: "defaultValue")

        #expect(value == "defaultValue")
    }

    @Test("optionalString prefers actual value over default")
    func optionalStringPrefersActualValue() {
        let tool = MockTool(name: "test")
        let arguments: [String: SendableValue] = [
            "units": .string("fahrenheit")
        ]

        let value = tool.optionalString("units", from: arguments, default: "celsius")

        #expect(value == "fahrenheit")
    }
}

private struct SemanticTypedTool: Tool {
    struct Input: Codable, Sendable {}
    struct Output: Codable, Sendable {
        let ok: Bool
    }

    let name = "semantic_typed_tool"
    let description = "Typed tool with explicit semantics"
    let parameters: [ToolParameter] = []
    let executionSemantics = ToolExecutionSemantics(
        sideEffectLevel: .readOnly,
        retryPolicy: .safe,
        approvalRequirement: .never,
        resultDurability: .artifactBacked
    )

    func execute(_: Input) async throws -> Output {
        Output(ok: true)
    }
}
