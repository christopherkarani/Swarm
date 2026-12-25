// ToolGuardrailTests.swift
// SwarmTests

import Foundation
@testable import Swarm
import Testing

// MARK: - ToolInputGuardrailTests

@Suite("ToolInputGuardrail Tests")
struct ToolInputGuardrailTests {
    @Test("ClosureToolInputGuardrail validates input arguments")
    func closureToolInputGuardrailValidation() async throws {
        // Given
        let guardrail = ClosureToolInputGuardrail(name: "argument_checker") { data in
            // Check for required argument
            guard data.arguments["api_key"] != nil else {
                return .tripwire(message: "Missing API key")
            }
            return .passed(message: "API key present")
        }

        // When - missing API key
        let tool = MockTool(name: "api_call")
        let invalidData = ToolGuardrailData(
            tool: tool,
            arguments: [:],
            agent: nil,
            context: nil
        )
        let failResult = try await guardrail.validate(invalidData)

        // Then
        #expect(failResult.tripwireTriggered == true)
        #expect(failResult.message == "Missing API key")

        // When - API key present
        let validData = ToolGuardrailData(
            tool: tool,
            arguments: ["api_key": .string("secret123")],
            agent: nil,
            context: nil
        )
        let passResult = try await guardrail.validate(validData)

        // Then
        #expect(passResult.tripwireTriggered == false)
        #expect(passResult.message == "API key present")
    }
}

// MARK: - ToolOutputGuardrailTests

@Suite("ToolOutputGuardrail Tests")
struct ToolOutputGuardrailTests {
    @Test("ClosureToolOutputGuardrail validates output value")
    func closureToolOutputGuardrailValidation() async throws {
        // Given
        let guardrail = ClosureToolOutputGuardrail(name: "output_size_checker") { _, output in
            // Check output size
            if let str = output.stringValue, str.count > 1000 {
                return .tripwire(message: "Output too large")
            }
            return .passed(message: "Output size acceptable")
        }

        let tool = MockTool(name: "text_generator")
        let data = ToolGuardrailData(
            tool: tool,
            arguments: [:],
            agent: nil,
            context: nil
        )

        // When - small output
        let smallOutput: SendableValue = .string("Hello")
        let passResult = try await guardrail.validate(data, output: smallOutput)

        // Then
        #expect(passResult.tripwireTriggered == false)
        #expect(passResult.message == "Output size acceptable")

        // When - large output
        let largeOutput: SendableValue = .string(String(repeating: "x", count: 1500))
        let tripResult = try await guardrail.validate(data, output: largeOutput)

        // Then
        #expect(tripResult.tripwireTriggered == true)
        #expect(tripResult.message == "Output too large")
    }
}
