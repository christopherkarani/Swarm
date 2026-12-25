// ResponseTrackerTests+ConcurrencyTests.swift
// SwarmTests
//
// Concurrency and clear operation tests for ResponseTracker.

import Foundation
@testable import Swarm
import Testing

// MARK: - ResponseTrackerConcurrencyTests

@Suite("ResponseTracker Concurrency Tests")
struct ResponseTrackerConcurrencyTests {
    // MARK: - Clear Operations Tests

    @Test("Clear history for specific session")
    func testClearHistory() async {
        let tracker = ResponseTracker()

        // Add responses to multiple sessions
        await tracker.recordResponse(makeTestResponse(id: "resp1"), sessionId: "session1")
        await tracker.recordResponse(makeTestResponse(id: "resp2"), sessionId: "session1")
        await tracker.recordResponse(makeTestResponse(id: "resp3"), sessionId: "session2")

        // Clear session1
        await tracker.clearHistory(for: "session1")

        // Session1 should be empty
        let s1Count = await tracker.getCount(for: "session1")
        #expect(s1Count == 0)

        let s1Response = await tracker.getResponse(responseId: "resp1", sessionId: "session1")
        #expect(s1Response == nil)

        // Session2 should be unaffected
        let s2Count = await tracker.getCount(for: "session2")
        #expect(s2Count == 1)

        let s2Response = await tracker.getResponse(responseId: "resp3", sessionId: "session2")
        #expect(s2Response != nil)
    }

    @Test("Clear all history")
    func testClearAllHistory() async {
        let tracker = ResponseTracker()

        // Add responses to multiple sessions
        await tracker.recordResponse(makeTestResponse(), sessionId: "session1")
        await tracker.recordResponse(makeTestResponse(), sessionId: "session2")
        await tracker.recordResponse(makeTestResponse(), sessionId: "session3")

        // Verify we have sessions
        let sessionsBefore = await tracker.getAllSessionIds()
        #expect(sessionsBefore.count == 3)

        // Clear all
        await tracker.clearAllHistory()

        // All sessions should be empty
        let sessionsAfter = await tracker.getAllSessionIds()
        #expect(sessionsAfter.isEmpty)

        let totalCount = await tracker.getTotalResponseCount()
        #expect(totalCount == 0)
    }

    @Test("Clear non-existent session is safe")
    func clearNonExistentSessionIsSafe() async {
        let tracker = ResponseTracker()

        // Add a response
        await tracker.recordResponse(makeTestResponse(), sessionId: "session1")

        // Clear a non-existent session (should not crash or affect other sessions)
        await tracker.clearHistory(for: "non_existent_session")

        // Original session should be unaffected
        let count = await tracker.getCount(for: "session1")
        #expect(count == 1)
    }
}

// MARK: - Module-level helper for concurrent tasks

private func makeTestResponse(
    id: String = UUID().uuidString,
    output: String = "test output",
    agentName: String = "TestAgent",
    timestamp: Date = Date()
) -> AgentResponse {
    AgentResponse(
        responseId: id,
        output: output,
        agentName: agentName,
        timestamp: timestamp,
        metadata: [:],
        toolCalls: [],
        usage: nil
    )
}
