#if SWARM_INTEGRATIONS
// HiveRuntimeEnqueueTests.swift
// HiveSwarm
//
// Regression tests for the shared run/resume/applyExternalWrites enqueue path
// (P2-1 dedupe). Self-contained on HiveCore: no Swarm imports.

import Foundation
@testable import HiveCore
import Testing

private enum EnqueueTestSchema: HiveSchema {
    typealias Context = Void
    typealias Input = String

    enum Channels {
        static let messages = HiveChannelKey<EnqueueTestSchema, [String]>(HiveChannelID("messages"))
    }

    static let channelSpecs: [AnyHiveChannelSpec<EnqueueTestSchema>] = [
        AnyHiveChannelSpec(
            HiveChannelSpec(
                key: Channels.messages,
                scope: .global,
                reducer: .append(),
                updatePolicy: .multi,
                initial: { [] },
                persistence: .untracked
            )
        )
    ]

    static func inputWrites(
        _ input: String,
        inputContext: HiveInputContext
    ) throws -> [AnyHiveWrite<EnqueueTestSchema>] {
        [AnyHiveWrite(Channels.messages, [input])]
    }
}

private struct EnqueueNoopClock: HiveClock {
    func nowNanoseconds() -> UInt64 { 0 }
    func sleep(nanoseconds: UInt64) async throws { try await Task.sleep(nanoseconds: nanoseconds) }
}

private struct EnqueueNoopLogger: HiveLogger {
    func debug(_ message: String, metadata: [String: String]) {}
    func info(_ message: String, metadata: [String: String]) {}
    func error(_ message: String, metadata: [String: String]) {}
}

@Suite("HiveRuntime shared enqueue path")
struct HiveRuntimeEnqueueTests {
    private func makeRuntime() throws -> HiveRuntime<EnqueueTestSchema> {
        var builder = HiveGraphBuilder<EnqueueTestSchema>(start: [HiveNodeID("Start")])
        builder.addNode(HiveNodeID("Start")) { input in
            let messages = try input.store.get(EnqueueTestSchema.Channels.messages)
            return HiveNodeOutput(
                writes: [AnyHiveWrite(EnqueueTestSchema.Channels.messages, messages + ["done"])],
                next: .end
            )
        }
        let graph = try builder.compile()
        let environment = HiveEnvironment<EnqueueTestSchema>(
            context: (),
            clock: EnqueueNoopClock(),
            logger: EnqueueNoopLogger(),
            checkpointStore: nil
        )
        return try HiveRuntime(graph: graph, environment: environment)
    }

    private func expectInvalidBoundsMaxSteps(
        _ expression: () async throws -> HiveRunOutcome<EnqueueTestSchema>,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        do {
            _ = try await expression()
            Issue.record("Expected HiveRunOptionsValidationError", sourceLocation: sourceLocation)
        } catch let error as HiveRunOptionsValidationError {
            #expect(
                error == .invalidBounds(option: "maxSteps", reason: "must be >= 0"),
                sourceLocation: sourceLocation
            )
        } catch {
            Issue.record("Wrong error type: \(error)", sourceLocation: sourceLocation)
        }
    }

    @Test("run/resume/applyExternalWrites share fail-fast validation")
    func allEntryPointsFailFastOnInvalidOptions() async throws {
        let runtime = try makeRuntime()
        let badOptions = HiveRunOptions(maxSteps: -1)

        let runHandle = await runtime.run(
            threadID: HiveThreadID("enqueue-failfast"),
            input: "hello",
            options: badOptions
        )
        await expectInvalidBoundsMaxSteps { try await runHandle.outcome.value }

        // Bogus interrupt: validation must fail before interrupt lookup.
        let resumeHandle = await runtime.resume(
            threadID: HiveThreadID("enqueue-failfast"),
            interruptID: HiveInterruptID("bogus"),
            payload: "",
            options: badOptions
        )
        await expectInvalidBoundsMaxSteps { try await resumeHandle.outcome.value }

        let writesHandle = await runtime.applyExternalWrites(
            threadID: HiveThreadID("enqueue-failfast"),
            writes: [],
            options: badOptions
        )
        await expectInvalidBoundsMaxSteps { try await writesHandle.outcome.value }
    }

    @Test("attempts on the same thread serialize through the shared queue")
    func sameThreadAttemptsSerialize() async throws {
        let runtime = try makeRuntime()
        let options = HiveRunOptions(maxSteps: 5, checkpointPolicy: .disabled)
        let threadID = HiveThreadID("enqueue-serial")

        let first = await runtime.run(threadID: threadID, input: "one", options: options)
        let second = await runtime.run(threadID: threadID, input: "two", options: options)

        let firstOutcome = try await first.outcome.value
        let secondOutcome = try await second.outcome.value

        guard case .finished = firstOutcome else {
            Issue.record("First attempt did not finish: \(firstOutcome)")
            return
        }
        guard case .finished = secondOutcome else {
            Issue.record("Second attempt did not finish: \(secondOutcome)")
            return
        }
    }

    /// A run whose node schedules itself forever, with room for few unread events.
    ///
    /// The run holds its runtime weakly, so the caller keeps the runtime alive.
    private func startEndlessRun() async throws
        -> (runtime: HiveRuntime<EnqueueTestSchema>, handle: HiveRunHandle<EnqueueTestSchema>) {
        let node = HiveNodeID("Loop")
        var builder = HiveGraphBuilder<EnqueueTestSchema>(start: [node])
        builder.addNode(node) { _ in HiveNodeOutput(next: .to([node])) }
        let environment = HiveEnvironment<EnqueueTestSchema>(
            context: (),
            clock: EnqueueNoopClock(),
            logger: EnqueueNoopLogger(),
            checkpointStore: nil
        )
        let runtime = try HiveRuntime(graph: builder.compile(), environment: environment)
        let handle = await runtime.run(
            threadID: HiveThreadID("endless"),
            input: "go",
            options: HiveRunOptions(maxSteps: .max, checkpointPolicy: .disabled, eventBufferCapacity: 1)
        )
        return (runtime, handle)
    }

    /// The run's outcome, or `nil` when it is still running after ten seconds.
    ///
    /// A blocked run cannot be cancelled, so a plain `await` would hang the test process.
    private func outcomeWithinLimit(
        of handle: HiveRunHandle<EnqueueTestSchema>
    ) async throws -> HiveRunOutcome<EnqueueTestSchema>? {
        let (results, continuation) = AsyncStream<Result<HiveRunOutcome<EnqueueTestSchema>, any Error>>.makeStream()
        Task {
            continuation.yield(await handle.outcome.result)
            continuation.finish()
        }
        Task {
            try await Task.sleep(for: .seconds(10))
            continuation.finish()
        }
        for await result in results {
            return try result.get()
        }
        return nil
    }

    @Test("cancelling a run wakes it when nobody reads its events")
    func cancellationWakesBlockedRun() async throws {
        let (runtime, handle) = try await startEndlessRun()
        defer { withExtendedLifetime(runtime) {} }
        // Enough for the run to fill its event buffers and block.
        try await Task.sleep(for: .milliseconds(300))
        handle.outcome.cancel()

        guard case .cancelled = try await outcomeWithinLimit(of: handle) else {
            Issue.record("the cancelled run did not end")
            return
        }
    }

    @Test("discarding a run's events ends the event stream")
    func discardingEventsEndsStream() async throws {
        let (runtime, handle) = try await startEndlessRun()
        defer { withExtendedLifetime(runtime) {} }
        handle.discardEvents()
        for try await _ in handle.events {}
        handle.outcome.cancel()

        guard case .cancelled = try await outcomeWithinLimit(of: handle) else {
            Issue.record("the cancelled run did not end")
            return
        }
    }

    @Test("events emitted after cancellation are queued past the capacity, in order")
    func eventsAfterCancellationAreKept() async throws {
        let controller = HiveEventStreamController(capacity: 2)
        controller.liftBackpressure()
        for index in 0 ..< 10 {
            let result = controller.enqueue(
                eventIndex: UInt64(index),
                runID: HiveRunID(UUID()),
                attemptID: HiveRunAttemptID(UUID()),
                kind: .runFinished,
                stepIndex: nil,
                taskOrdinal: nil,
                metadata: [:]
            )
            #expect(result == .enqueued)
        }
        controller.finish()

        var received: [UInt64] = []
        for try await event in controller.makeStream() {
            received.append(event.id.eventIndex)
        }
        #expect(received == Array(0 ..< 10))
    }
}
#endif
