// GuardrailErrorTests.swift
// SwarmTests

import Foundation
@testable import Swarm
import Testing

// MARK: - GuardrailErrorTests

@Suite("GuardrailError Tests")
struct GuardrailErrorTests {
    // MARK: - LocalizedError Conformance Tests

    @Test("Input tripwire error has descriptive errorDescription")
    func inputTripwireErrorDescription() {
        // Given
        let error = GuardrailError.inputTripwireTriggered(
            guardrailName: "TestGuard",
            message: "Input blocked",
            outputInfo: nil
        )

        // When
        let description = error.errorDescription

        // Then
        #expect(description != nil)
        #expect(description!.contains("TestGuard"))
        #expect(description!.contains("Input blocked"))
    }

    @Test("Output tripwire error has descriptive errorDescription")
    func outputTripwireErrorDescription() {
        // Given
        let error = GuardrailError.outputTripwireTriggered(
            guardrailName: "OutputGuard",
            agentName: "MyAgent",
            message: "Output blocked",
            outputInfo: nil
        )

        // When
        let description = error.errorDescription

        // Then
        #expect(description != nil)
        #expect(description!.contains("OutputGuard"))
        #expect(description!.contains("MyAgent"))
        #expect(description!.contains("Output blocked"))
    }

    @Test("Tool input tripwire error has descriptive errorDescription")
    func toolInputTripwireErrorDescription() {
        // Given
        let error = GuardrailError.toolInputTripwireTriggered(
            guardrailName: "ToolGuard",
            toolName: "SearchTool",
            message: "Tool input blocked",
            outputInfo: nil
        )

        // When
        let description = error.errorDescription

        // Then
        #expect(description != nil)
        #expect(description!.contains("ToolGuard"))
        #expect(description!.contains("SearchTool"))
        #expect(description!.contains("Tool input blocked"))
    }

    @Test("Tool output tripwire error has descriptive errorDescription")
    func toolOutputTripwireErrorDescription() {
        // Given
        let error = GuardrailError.toolOutputTripwireTriggered(
            guardrailName: "OutputFilter",
            toolName: "WebTool",
            message: "Tool output blocked",
            outputInfo: nil
        )

        // When
        let description = error.errorDescription

        // Then
        #expect(description != nil)
        #expect(description!.contains("OutputFilter"))
        #expect(description!.contains("WebTool"))
        #expect(description!.contains("Tool output blocked"))
    }

    @Test("Execution failed error has descriptive errorDescription")
    func executionFailedErrorDescription() {
        // Given
        let errorMessage = "Test failure occurred"
        let error = GuardrailError.executionFailed(
            guardrailName: "AsyncGuard",
            underlyingError: errorMessage
        )

        // When
        let description = error.errorDescription

        // Then
        #expect(description != nil)
        #expect(description!.contains("AsyncGuard"))
        #expect(description!.contains("Test failure"))
    }
}
