// TracerTests+TypeErasure.swift
// Swarm Framework
//
// AnyTracer type erasure tests

import Foundation
@testable import Swarm
import Testing

// MARK: - AnyTracer Tests

@Suite("AnyTracer Tests")
struct AnyTracerTests {
    @Test("AnyTracer forwards trace calls to wrapped tracer")
    func forwardsTraceCallsToWrappedTracer() async {
        // Given
        let spy = SpyTracer()
        let wrapped = AnyTracer(spy)

        let traceId = UUID()
        let event = TraceEvent.agentStart(
            traceId: traceId,
            agentName: "TestAgent"
        )

        // When
        await wrapped.trace(event)

        // Then
        let spyEvents = await spy.tracedEvents
        #expect(spyEvents.count == 1)
        #expect(spyEvents.first?.kind == .agentStart)
    }

    @Test("AnyTracer forwards flush calls to wrapped tracer")
    func forwardsFlushCallsToWrappedTracer() async {
        // Given
        let spy = SpyTracer()
        let wrapped = AnyTracer(spy)

        // When
        await wrapped.flush()

        // Then
        let flushCount = await spy.flushCallCount
        #expect(flushCount == 1)
    }
}
