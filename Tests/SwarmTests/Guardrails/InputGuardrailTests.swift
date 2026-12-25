// InputGuardrailTests.swift
// SwarmTests

import Foundation
@testable import Swarm
import Testing

// MARK: - InputGuardrailTests

@Suite("InputGuardrail Tests")
struct InputGuardrailTests {
    // MARK: - InputGuard Tests

    @Test("InputGuard initializes with name and handler")
    func inputGuardInitialization() {
        // When
        let guardrail = InputGuard("TestGuardrail") { _, _ in
            .passed()
        }

        // Then
        #expect(guardrail.name == "TestGuardrail")
    }

    @Test("InputGuard validates with passed result")
    func inputGuardPassedResult() async throws {
        // Given
        let guardrail = InputGuard("PassGuardrail") { _, _ in
            .passed(message: "Input is valid")
        }

        // When
        let result = try await guardrail.validate("test input", context: nil)

        // Then
        #expect(result.tripwireTriggered == false)
        #expect(result.message == "Input is valid")
    }

    @Test("InputGuard validates with tripwire result")
    func inputGuardTripwireResult() async throws {
        // Given
        let guardrail = InputGuard("TripwireGuardrail") { _, _ in
            .tripwire(message: "Sensitive data detected")
        }

        // When
        let result = try await guardrail.validate("SSN: 123-45-6789", context: nil)

        // Then
        #expect(result.tripwireTriggered == true)
        #expect(result.message == "Sensitive data detected")
    }

    @Test("InputGuard handler receives input")
    func inputGuardReceivesInput() async throws {
        // Given
        actor InputCapture {
            var value: String?
            func set(_ newValue: String) { value = newValue }
            func get() -> String? { value }
        }

        let capture = InputCapture()
        let guardrail = InputGuard("CaptureGuardrail") { input, _ in
            await capture.set(input)
            return .passed()
        }

        // When
        _ = try await guardrail.validate("test input", context: nil)

        // Then
        let capturedInput = await capture.get()
        #expect(capturedInput == "test input")
    }

    @Test("InputGuard handler receives context")
    func inputGuardReceivesContext() async throws {
        // Given
        let testContext = AgentContext(input: "test")
        await testContext.set("customKey", value: .string("original"))

        actor ContextCapture {
            var value: AgentContext?
            func set(_ newValue: AgentContext?) { value = newValue }
            func get() -> AgentContext? { value }
        }

        let capture = ContextCapture()
        let guardrail = InputGuard("ContextGuardrail") { _, context in
            await capture.set(context)
            return .passed()
        }

        // When
        _ = try await guardrail.validate("test", context: testContext)

        // Then
        let capturedContext = await capture.get()
        #expect(capturedContext != nil)
        let customValue = await capturedContext?.get("customKey")
        #expect(customValue?.stringValue == "original")
    }

    @Test("InputGuard propagates errors from handler")
    func inputGuardThrowsError() async {
        // Given
        struct TestError: Error {}
        let guardrail = InputGuard("ErrorGuardrail") { _, _ in
            throw TestError()
        }

        // When/Then
        await #expect(throws: TestError.self) {
            _ = try await guardrail.validate("test", context: nil)
        }
    }
}
