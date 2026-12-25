// MockSummarizer.swift
// Swarm Framework
//
// Mock summarizer for testing memory systems.

import Foundation
@testable import Swarm

// MARK: - MockSummarizer

/// Mock summarizer for testing.
///
/// Provides controllable summarization behavior for unit tests.
/// Tracks all calls for verification.
///
/// ## Usage
///
/// ```swift
/// let mock = MockSummarizer()
/// await mock.stub(result: "Test summary")
///
/// let memory = SummaryMemory(summarizer: mock)
/// // ... perform operations ...
///
/// #expect(await mock.callCount == 1)
/// ```
public actor MockSummarizer: Summarizer {
    public var isAvailableValue: Bool

    public var summarizeResult: String

    public var summarizeCalls: [(text: String, maxTokens: Int)] = []

    public var shouldThrow: Bool

    public var errorToThrow: Error

    // MARK: - Summarizer Protocol

    public var isAvailable: Bool {
        get async { isAvailableValue }
    }

    public var lastCall: (text: String, maxTokens: Int)? {
        summarizeCalls.last
    }

    public var callCount: Int {
        summarizeCalls.count
    }

    public init(
        isAvailable: Bool = true,
        result: String = "Mock summary",
        shouldThrow: Bool = false,
        error: Error = SummarizerError.unavailable,
    ) {
        isAvailableValue = isAvailable
        summarizeResult = result
        self.shouldThrow = shouldThrow
        errorToThrow = error
    }

    public func summarize(_ text: String, maxTokens: Int) async throws -> String {
        summarizeCalls.append((text, maxTokens))

        if shouldThrow {
            throw errorToThrow
        }

        return summarizeResult
    }

    // MARK: - Test Helpers

    public func stub(result: String) {
        summarizeResult = result
        shouldThrow = false
    }

    public func stub(error: Error) {
        errorToThrow = error
        shouldThrow = true
    }

    public func stub(available: Bool) {
        isAvailableValue = available
    }
}

// MARK: - Convenience Factory

public extension MockSummarizer {
    /// Creates a mock that always succeeds with a given result.
    static func succeeding(with result: String = "Mock summary") -> MockSummarizer {
        MockSummarizer(result: result)
    }

    /// Creates a mock that always fails with a given error.
    static func failing(with error: Error = SummarizerError.unavailable) -> MockSummarizer {
        MockSummarizer(shouldThrow: true, error: error)
    }

    /// Creates a mock that reports as unavailable.
    static func unavailable() -> MockSummarizer {
        MockSummarizer(isAvailable: false)
    }
}
