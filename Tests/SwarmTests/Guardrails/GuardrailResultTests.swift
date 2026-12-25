// GuardrailResultTests.swift
// SwarmTests

import Foundation
@testable import Swarm
import Testing

// MARK: - GuardrailResultTests

@Suite("GuardrailResult Tests")
struct GuardrailResultTests {
    // MARK: - Passed Result Tests

    @Test("Passed result has tripwireTriggered set to false")
    func passedResultDefaults() {
        // When
        let result = GuardrailResult.passed()

        // Then
        #expect(result.tripwireTriggered == false)
        #expect(result.message == nil)
        #expect(result.outputInfo == nil)
        #expect(result.metadata.isEmpty)
    }

    @Test("Passed result with all parameters")
    func passedResultWithAllParameters() {
        // Given
        let message = "All checks passed"
        let outputInfo: SendableValue = .dictionary(["status": .string("ok")])
        let metadata: [String: SendableValue] = ["timestamp": .int(1_234_567_890)]

        // When
        let result = GuardrailResult.passed(
            message: message,
            outputInfo: outputInfo,
            metadata: metadata
        )

        // Then
        #expect(result.tripwireTriggered == false)
        #expect(result.message == message)
        #expect(result.outputInfo == outputInfo)
        #expect(result.metadata == metadata)
    }

    // MARK: - Tripwire Result Tests

    @Test("Tripwire result has tripwireTriggered set to true")
    func tripwireResult() {
        // Given
        let message = "Sensitive data detected"

        // When
        let result = GuardrailResult.tripwire(message: message)

        // Then
        #expect(result.tripwireTriggered == true)
        #expect(result.message == message)
        #expect(result.outputInfo == nil)
        #expect(result.metadata.isEmpty)
    }

    @Test("Tripwire result with all parameters")
    func tripwireResultWithAllParameters() {
        // Given
        let message = "Content filter triggered"
        let outputInfo: SendableValue = .string("Inappropriate content found")
        let metadata: [String: SendableValue] = [
            "severity": .string("high"),
            "category": .string("profanity")
        ]

        // When
        let result = GuardrailResult.tripwire(
            message: message,
            outputInfo: outputInfo,
            metadata: metadata
        )

        // Then
        #expect(result.tripwireTriggered == true)
        #expect(result.message == message)
        #expect(result.outputInfo == outputInfo)
        #expect(result.metadata == metadata)
    }
}
