// SummaryMemoryTests.swift
// Swarm Framework

import Foundation
@testable import Swarm
import Testing

@Suite("SummaryMemory Tests")
struct SummaryMemoryTests {
    /// A memory that has just crossed its threshold, so older messages are summarized.
    private static func makeSummarizedMemory(summary: String) async -> SummaryMemory {
        let summarizer = MockSummarizer()
        await summarizer.stub(result: summary)

        // With recentMessageCount=5, the minimum threshold is 15 (5+10).
        let memory = SummaryMemory(
            configuration: .init(recentMessageCount: 5, summarizationThreshold: 15),
            summarizer: summarizer
        )
        for i in 1...15 {
            await memory.add(.user("Message \(i)"))
        }
        return memory
    }

    // MARK: - Initialization Tests

    @Test("Creates with default configuration")
    func defaultInit() async {
        let memory = SummaryMemory()

        let config = await memory.configuration
        #expect(config.recentMessageCount == 20)
        #expect(config.summarizationThreshold == 50)
        #expect(config.summaryTokenTarget == 500)
    }

    @Test("Configuration enforces minimums")
    func configurationMinimums() async {
        let config = SummaryMemory.Configuration(
            recentMessageCount: 1,
            summarizationThreshold: 5,
            summaryTokenTarget: 10
        )

        #expect(config.recentMessageCount >= 5)
        #expect(config.summarizationThreshold >= 15) // recentMessageCount + 10
        #expect(config.summaryTokenTarget >= 100)
    }

    // MARK: - Add Tests

    @Test("Adds messages before threshold")
    func addBeforeThreshold() async {
        let memory = SummaryMemory(
            configuration: .init(summarizationThreshold: 100)
        )

        await memory.add(.user("Hello"))
        await memory.add(.assistant("Hi"))

        #expect(await memory.count == 2)
        #expect(await memory.hasSummary == false)
    }

    @Test("Tracks total messages added")
    func totalMessagesTracking() async {
        let memory = SummaryMemory()

        await memory.add(.user("1"))
        await memory.add(.user("2"))
        await memory.add(.user("3"))

        #expect(await memory.totalMessages == 3)
    }

    // MARK: - Summarization Tests

    @Test("Keeps recent messages after summarization")
    func keepsRecentMessages() async {
        let memory = await Self.makeSummarizedMemory(summary: "Summary of old messages")

        // Should have kept only recent messages
        #expect(await memory.count == 5)
    }

    @Test("Creates summary from old messages")
    func createsSummary() async {
        let memory = await Self.makeSummarizedMemory(summary: "This is the summary")

        #expect(await memory.hasSummary == true)
        #expect(await memory.currentSummary == "This is the summary")
    }

    // MARK: - Fallback Tests

    @Test("Falls back when summarizer unavailable")
    func fallbackWhenUnavailable() async {
        let unavailableSummarizer = MockSummarizer()
        await unavailableSummarizer.stub(available: false)

        let fallbackSummarizer = MockSummarizer()
        await fallbackSummarizer.stub(result: "Fallback summary")

        // Note: With recentMessageCount=5, minimum threshold is enforced to 15 (5+10)
        let config = SummaryMemory.Configuration(
            recentMessageCount: 5,
            summarizationThreshold: 15
        )
        let memory = SummaryMemory(
            configuration: config,
            summarizer: unavailableSummarizer,
            fallbackSummarizer: fallbackSummarizer
        )

        for i in 1...15 {
            await memory.add(.user("Message \(i)"))
        }

        let fallbackCalls = await fallbackSummarizer.callCount
        #expect(fallbackCalls >= 1)
    }

    @Test("Handles summarization failure gracefully")
    func handlesSummarizationFailure() async {
        let failingSummarizer = MockSummarizer()
        await failingSummarizer.stub(error: SummarizerError.unavailable)

        // Note: With recentMessageCount=5, minimum threshold is enforced to 15 (5+10)
        let config = SummaryMemory.Configuration(
            recentMessageCount: 5,
            summarizationThreshold: 15
        )
        let memory = SummaryMemory(
            configuration: config,
            summarizer: failingSummarizer,
            fallbackSummarizer: failingSummarizer
        )

        // Should not crash
        for i in 1...15 {
            await memory.add(.user("Message \(i)"))
        }

        // Should still have some summary (fallback to truncation)
        // or keep recent messages
        #expect(await memory.count == 5)
    }

    @Test("Does not start overlapping summarizations while a summarizer is suspended")
    func serializesSuspendedSummarization() async throws {
        let summarizer = BlockingEchoSummarizer()
        let config = SummaryMemory.Configuration(
            recentMessageCount: 5,
            summarizationThreshold: 15
        )
        let memory = SummaryMemory(configuration: config, summarizer: summarizer)

        let firstBatch = Task {
            for index in 1...15 {
                await memory.add(.user("Message \(index)"))
            }
        }
        await summarizer.waitForCallCount(1)

        let secondBatch = Task {
            for index in 16...25 {
                await memory.add(.user("Message \(index)"))
            }
        }
        try await Task.sleep(for: .milliseconds(50))

        #expect(await summarizer.callCount == 1)

        await summarizer.releaseAll()
        await firstBatch.value
        await secondBatch.value

        let context = await memory.context(for: "history", tokenLimit: 10_000)
        #expect(context.contains("Message 1"))
        #expect(context.contains("Message 20"))
        #expect(context.contains("Message 25"))
    }

    // MARK: - Context Retrieval Tests

    @Test("Context includes summary when present")
    func contextIncludesSummary() async {
        let memory = await Self.makeSummarizedMemory(summary: "Summary content")

        let context = await memory.context(for: "test", tokenLimit: 2000)

        #expect(context.contains("summary"))
    }

    // MARK: - Clear Tests

    @Test("Clear removes messages and summary")
    func testClear() async {
        let memory = await Self.makeSummarizedMemory(summary: "Test summary")

        await memory.clear()

        #expect(await memory.isEmpty)
        #expect(await memory.hasSummary == false)
        #expect(await memory.totalMessages == 0)
    }

    // MARK: - Manual Operations Tests

    @Test("Force summarize works before threshold")
    func testForceSummarize() async {
        let mockSummarizer = MockSummarizer()
        await mockSummarizer.stub(result: "Forced summary")

        let config = SummaryMemory.Configuration(
            recentMessageCount: 5,
            summarizationThreshold: 100
        )
        let memory = SummaryMemory(
            configuration: config,
            summarizer: mockSummarizer
        )

        for i in 1...20 {
            await memory.add(.user("Message \(i)"))
        }

        // Before force summarize, no summary yet
        #expect(await memory.hasSummary == false)

        await memory.forceSummarize()

        #expect(await memory.hasSummary == true)
    }

    @Test("Set custom summary")
    func testSetSummary() async {
        let memory = SummaryMemory()

        await memory.setSummary("Custom summary")

        #expect(await memory.currentSummary == "Custom summary")
        #expect(await memory.hasSummary == true)
    }

    // MARK: - Diagnostics Tests

    @Test("Provides accurate diagnostics")
    func testDiagnostics() async {
        let memory = await Self.makeSummarizedMemory(summary: "Test summary")

        let diagnostics = await memory.diagnostics()

        #expect(diagnostics.recentMessageCount == 5)
        #expect(diagnostics.totalMessagesProcessed == 15)
        #expect(diagnostics.hasSummary == true)
        #expect(diagnostics.summarizationCount >= 1)
    }
}

private actor BlockingEchoSummarizer: Summarizer {
    private(set) var calls: [(text: String, maxTokens: Int)] = []
    private var callWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    private var released = false

    var isAvailable: Bool { true }

    var callCount: Int { calls.count }

    func summarize(_ text: String, maxTokens: Int) async throws -> String {
        calls.append((text, maxTokens))
        resumeCallWaiters()

        if !released {
            await withCheckedContinuation { continuation in
                releaseWaiters.append(continuation)
            }
        }

        return text
    }

    func waitForCallCount(_ target: Int) async {
        if calls.count >= target {
            return
        }
        await withCheckedContinuation { continuation in
            callWaiters.append((target, continuation))
        }
    }

    func releaseAll() {
        released = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func resumeCallWaiters() {
        var remaining: [(Int, CheckedContinuation<Void, Never>)] = []
        for waiter in callWaiters {
            if calls.count >= waiter.0 {
                waiter.1.resume()
            } else {
                remaining.append(waiter)
            }
        }
        callWaiters = remaining
    }
}
