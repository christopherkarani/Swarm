// TraceSpanTests.swift
// Swarm Framework
//
// Tests for TraceSpan struct and SpanStatus enum.

import Foundation
@testable import Swarm
import Testing

// MARK: - SpanStatusTests

@Suite("SpanStatus Tests")
struct SpanStatusTests {
    @Test("SpanStatus raw values are correct strings")
    func spanStatusRawValues() {
        #expect(SpanStatus.active.rawValue == "active")
        #expect(SpanStatus.ok.rawValue == "ok")
        #expect(SpanStatus.error.rawValue == "error")
        #expect(SpanStatus.cancelled.rawValue == "cancelled")
    }
}

// MARK: - TraceSpanTests

@Suite("TraceSpan Tests")
struct TraceSpanTests {
    // MARK: - Span Creation Tests

    @Test("Span creation with default values")
    func spanCreationWithDefaults() {
        let span = TraceSpan(name: "test-operation")

        #expect(span.name == "test-operation")
        #expect(span.parentSpanId == nil)
        #expect(span.endTime == nil)
        #expect(span.status == .active)
        #expect(span.metadata.isEmpty)
        #expect(span.id != UUID(uuidString: "00000000-0000-0000-0000-000000000000"))
    }

    // MARK: - Duration Calculation Tests

    @Test("Duration is nil when span is active (no endTime)")
    func durationNilWhenActive() {
        let span = TraceSpan(name: "active-span")

        #expect(span.duration == nil)
        #expect(span.status == .active)
        #expect(span.endTime == nil)
    }

    @Test("Duration is calculated when endTime is set")
    func durationCalculatedWhenEndTimeSet() {
        let startTime = Date(timeIntervalSince1970: 1000)
        let endTime = Date(timeIntervalSince1970: 1005)

        let span = TraceSpan(
            name: "completed-span",
            startTime: startTime,
            endTime: endTime,
            status: .ok
        )

        #expect(span.duration != nil)
        #expect(span.duration! == 5.0)
    }

    // MARK: - Completed Method Tests

    @Test("completed() returns new span with endTime and status")
    func completedMethodReturnsNewSpan() {
        let originalSpan = TraceSpan(name: "original-span")

        let completedSpan = originalSpan.completed()

        #expect(completedSpan.id == originalSpan.id)
        #expect(completedSpan.name == originalSpan.name)
        #expect(completedSpan.startTime == originalSpan.startTime)
        #expect(completedSpan.parentSpanId == originalSpan.parentSpanId)
        #expect(completedSpan.metadata == originalSpan.metadata)
        #expect(completedSpan.endTime != nil)
        #expect(completedSpan.status == .ok)
    }

    @Test("completed() with custom status")
    func completedWithCustomStatus() {
        let span = TraceSpan(name: "span-with-error")

        let errorSpan = span.completed(status: .error)
        let cancelledSpan = span.completed(status: .cancelled)

        #expect(errorSpan.status == .error)
        #expect(cancelledSpan.status == .cancelled)
        #expect(errorSpan.endTime != nil)
        #expect(cancelledSpan.endTime != nil)
    }

    @Test("completed() sets endTime close to current time")
    func completedSetsCurrentTime() {
        let span = TraceSpan(name: "test-span")
        let beforeComplete = Date()

        let completedSpan = span.completed()

        let afterComplete = Date()

        #expect(completedSpan.endTime != nil)
        #expect(completedSpan.endTime! >= beforeComplete)
        #expect(completedSpan.endTime! <= afterComplete)
    }
}
