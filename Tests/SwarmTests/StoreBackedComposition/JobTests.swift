import Foundation
import Testing
@testable import Swarm

@Suite("StoreBackedComposition Job")
struct StoreBackedCompositionJobTests {
    @Test("Job fan-out gives each child an isolated notes window")
    func jobFanOutGivesEachChildAnIsolatedWindow() async throws {
        let writerA = CapturingAgentRuntime(response: "section-a")
        let writerB = CapturingAgentRuntime(response: "section-b")

        let results = try await Job().run("topic") { session in
            #expect(session.input == "topic")
            await session.ingest(JobRecord(kind: "note", text: "alpha body"))
            await session.ingest(JobRecord(kind: "note", text: "beta body"))
            let alpha = await session.window(query: "alpha", tokenLimit: 400)
            let beta = await session.window(query: "beta", tokenLimit: 400)
            return try await session.fanOut([
                JobChild(name: "alpha", agent: writerA, brief: alpha),
                JobChild(name: "beta", agent: writerB, brief: beta),
            ])
        }

        let inputA = try #require(await writerA.inputs.first)
        let inputB = try #require(await writerB.inputs.first)
        #expect(inputA.contains("alpha body"))
        #expect(inputA.contains("beta body") == false)
        #expect(inputB.contains("beta body"))
        #expect(inputB.contains("alpha body") == false)
        #expect(results.map(\.name) == ["alpha", "beta"])
        #expect(results.map(\.result.output) == ["section-a", "section-b"])
    }

    @Test("one child failure cancels siblings")
    func childFailureCancelsSiblings() async {
        let failing = FailingAgentRuntime()
        let hanging = HangingAgentRuntime()

        do {
            _ = try await Job().run("topic") { session in
                try await session.fanOut([
                    JobChild(name: "slow", agent: hanging, brief: "wait"),
                    JobChild(name: "boom", agent: failing, brief: "fail"),
                ])
            }
            Issue.record("expected child failure")
        } catch let error as AgentError {
            #expect(error == .generationFailed(reason: "child failed"))
        } catch {
            Issue.record("unexpected error: \(error)")
        }
        #expect(await hanging.cancelled)
    }

    @Test("results are sorted by trimmed name")
    func resultsSortedByNameDespiteCompletionOrder() async throws {
        let beta = MockAgentRuntime(response: "b")
        let alpha = MockAgentRuntime(response: "a")

        let results = try await Job().run("topic") { session in
            try await session.fanOut([
                JobChild(name: "beta", agent: beta, brief: "b"),
                JobChild(name: " alpha ", agent: alpha, brief: "a"),
            ])
        }

        #expect(results.map(\.name) == ["alpha", "beta"])
        #expect(results.map(\.result.output) == ["a", "b"])
    }

    @Test("records() is ingest order; records(kind:) is exact kind")
    func recordsPreserveIngestOrderAndExactKind() async throws {
        let store = InMemoryJobStore()
        try await Job(store: store).run("topic") { session in
            await session.ingest(JobRecord(kind: "note", text: "first"))
            await session.ingest(JobRecord(kind: "outline", text: "middle"))
            await session.ingest(JobRecord(kind: "note", text: "second"))
            await session.ingest(JobRecord(kind: "notebook", text: "not-exact"))

            #expect(await session.records(kind: "note") == [
                JobRecord(kind: "note", text: "first"),
                JobRecord(kind: "note", text: "second"),
            ])
            #expect(await session.records(kind: "NOTE").isEmpty)
            #expect(await session.records(kind: "not").isEmpty)
        }

        #expect(await store.records() == [
            JobRecord(kind: "note", text: "first"),
            JobRecord(kind: "outline", text: "middle"),
            JobRecord(kind: "note", text: "second"),
            JobRecord(kind: "notebook", text: "not-exact"),
        ])
        #expect(await store.records(kind: "note") == [
            JobRecord(kind: "note", text: "first"),
            JobRecord(kind: "note", text: "second"),
        ])
    }

    @Test("records-only store still truncates windows through JobSession")
    func recordsOnlyStoreTruncatesWindowsThroughSession() async throws {
        let store = RecordingJobStore()
        try await Job(store: store).run("topic") { session in
            await session.ingest(JobRecord(kind: "note", text: "alpha body"))
            await session.ingest(JobRecord(kind: "note", text: "beta body"))
            let truncated = await session.window(query: "alpha", tokenLimit: 1)
            let full = await session.window(query: "alpha", tokenLimit: 100)
            #expect(truncated == "note")
            #expect(full == "note: alpha body")
            #expect(full.contains("beta body") == false)

            let kindHit = await session.window(query: "alpha-outline", tokenLimit: 100)
            #expect(kindHit == "")
            await session.ingest(JobRecord(kind: "alpha-outline", text: "later"))
            let afterIngest = await session.window(query: "alpha-outline", tokenLimit: 100)
            #expect(afterIngest == "alpha-outline: later")
        }
        #expect(await store.records().map(\.text) == ["alpha body", "beta body", "later"])
    }

    @Test("second fan-out fails")
    func secondFanOutFails() async {
        let agent = MockAgentRuntime(response: "ok")
        do {
            _ = try await Job().run("topic") { session in
                _ = try await session.fanOut([
                    JobChild(name: "alpha", agent: agent, brief: "a"),
                ])
                return try await session.fanOut([
                    JobChild(name: "beta", agent: agent, brief: "b"),
                ])
            }
            Issue.record("expected fanOutAlreadyUsed")
        } catch let error as JobError {
            #expect(error == .fanOutAlreadyUsed)
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    @Test("validation failure does not consume the fan-out")
    func validationFailureDoesNotConsumeFanOut() async throws {
        let agent = MockAgentRuntime(response: "ok")
        let results = try await Job().run("topic") { session in
            do {
                _ = try await session.fanOut([])
                Issue.record("expected emptyFanOut")
            } catch let error as JobError {
                #expect(error == .emptyFanOut)
            }
            return try await session.fanOut([
                JobChild(name: "alpha", agent: agent, brief: "a"),
            ])
        }
        #expect(results.map(\.name) == ["alpha"])
    }

    @Test("helper output is not auto-ingested")
    func helperOutputIsNotAutoIngested() async throws {
        let writer = MockAgentRuntime(response: "section")
        try await Job().run("topic") { session in
            await session.ingest(JobRecord(kind: "note", text: "alpha body"))
            _ = try await session.fanOut([
                JobChild(name: "alpha", agent: writer, brief: "a"),
            ])
            let notes = await session.records(kind: "note")
            #expect(notes == [JobRecord(kind: "note", text: "alpha body")])
            #expect(await session.records(kind: "section").isEmpty)
        }
    }
}

actor HangingAgentRuntime: AgentRuntime {
    nonisolated let tools: [any AnyJSONTool] = []
    nonisolated let instructions = "hang"
    nonisolated let configuration: AgentConfiguration = .default
    private var continuation: CheckedContinuation<AgentResult, Error>?
    private(set) var cancelled = false

    func run(
        _: String,
        session _: (any Session)?,
        observer _: (any AgentObserver)?
    ) async throws -> AgentResult {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if self.cancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.continuation = continuation
            }
        } onCancel: {
            Task { await self.resumeCancelled() }
        }
    }

    func resumeCancelled() {
        cancelled = true
        continuation?.resume(throwing: CancellationError())
        continuation = nil
    }

    nonisolated func stream(
        _: String,
        session _: (any Session)?,
        observer _: (any AgentObserver)?
    ) -> AsyncThrowingStream<AgentEvent, Error> {
        StreamHelper.makeTrackedStream { continuation in
            continuation.finish(throwing: CancellationError())
        }
    }

    func cancel() async {
        resumeCancelled()
    }
}

actor FailingAgentRuntime: AgentRuntime {
    nonisolated let tools: [any AnyJSONTool] = []
    nonisolated let instructions = "fail"
    nonisolated let configuration: AgentConfiguration = .default

    func run(
        _: String,
        session _: (any Session)?,
        observer _: (any AgentObserver)?
    ) async throws -> AgentResult {
        throw AgentError.generationFailed(reason: "child failed")
    }

    nonisolated func stream(
        _: String,
        session _: (any Session)?,
        observer _: (any AgentObserver)?
    ) -> AsyncThrowingStream<AgentEvent, Error> {
        StreamHelper.makeTrackedStream { continuation in
            continuation.finish(throwing: AgentError.generationFailed(reason: "child failed"))
        }
    }

    func cancel() async {}
}

/// Records-only `JobStore`. No `window` — truncation lives on `JobSession`.
actor RecordingJobStore: JobStore {
    private(set) var ingested: [JobRecord] = []

    func ingest(_ record: JobRecord) async {
        ingested.append(record)
    }

    func records() async -> [JobRecord] {
        ingested
    }

    func records(kind: String) async -> [JobRecord] {
        ingested.filter { $0.kind == kind }
    }
}
