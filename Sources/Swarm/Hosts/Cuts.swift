import Foundation

/// Ends answers early, such as when a person presses stop or talks over a voice.
///
/// What was written so far becomes the answer, so the chat holds what the person saw and nothing more.
final class Cuts: Sendable {
    private struct State {
        var writing: [String: @Sendable (String?) -> Void] = [:]
        /// Cuts that came while no reply was being written, such as during a tool.
        var early: [String: String?] = [:]
    }

    private let state = Locked(State())

    func cut(_ run: String, _ heard: String?) {
        let end = state.with { state in
            if let end = state.writing[run] { return end as (@Sendable (String?) -> Void)? }
            state.early[run] = .some(heard)
            return nil
        }
        end?(heard)
    }

    /// Asks the model, until it is done or the answer is cut.
    func reply(_ run: String, _ request: ModelRequest, _ model: any Model, _ writing: @escaping @Sendable (String) -> Void) async throws -> ModelReply {
        let (results, send) = AsyncThrowingStream.makeStream(of: ModelReply.self)
        let soFar = Locked("")
        let end: @Sendable (String?) -> Void = { heard in
            let text = heard ?? soFar.with { $0 }
            // It was paid for up to here.
            send.yield(ModelReply(.answer(.string(text.isEmpty ? "(Stopped)" : text)), model: "stopped", inputTokens: Fit.tokens(request), outputTokens: Fit.tokens(text)))
            send.finish()
        }
        let early = state.with { state -> String?? in
            state.writing[run] = end
            return state.early.removeValue(forKey: run)
        }
        defer { state.with { $0.writing[run] = nil } }
        if let early { end(early) }
        let asking = Task {
            do {
                send.yield(try await model.reply(to: request) { text in
                    soFar.with { $0 = text }
                    writing(text)
                })
                send.finish()
            } catch {
                send.finish(throwing: error)
            }
        }
        defer { asking.cancel() }
        for try await reply in results { return reply }
        throw CancellationError()
    }

    func forget(_ run: String) { state.with { $0.early[run] = nil } }
}

extension World {
    /// Ends the answer a run is writing in this process. What was written so far becomes the answer.
    ///
    /// - Parameter heard: The part that reached the person, if that is less than what was written.
    public func cut(_ run: String, to heard: String? = nil) { cuts.cut(run, heard) }
}

extension World {
    /// Does something that only one process may do at a time. Returns nil if another one is doing it.
    ///
    /// The right to do it is kept as the lease on an empty run, so every store can do this.
    package func alone<Result: Sendable>(_ name: String, for seconds: Double, _ body: @escaping @Sendable () async throws -> Result) async throws -> Result? {
        let nothing = Blueprint(name: "alone", about: "Holds a place.", input: "input", file: "", takes: .nothing, gives: .nothing, steps: [])
        if try await store.load(name) == nil {
            do { try await store.create(SavedRun(SavedRun(id: name, person: "swarm", agent: nothing, input: .null, startedAt: now()), adding: [Event(id: 0, step: "", line: 0, at: now(), madeFrom: [], fact: .finished(.null))])) } catch StoreError.alreadyExists {}
        }
        guard let lease = try await store.claim(name, for: seconds) else { return nil }
        let done: Swift.Result<Result, any Error>
        do {
            done = .success(try await withThrowingTaskGroup(of: Result?.self) { group in
                group.addTask { try await body() }
                group.addTask {
                    while true {
                        try await Task.sleep(for: .seconds(seconds / 3))
                        // Once this fails, someone else may have begun.
                        try await store.renew(lease, for: seconds)
                    }
                }
                defer { group.cancelAll() }
                while let result = try await group.next() { if let result { return result } }
                throw CancellationError()
            })
        } catch { done = .failure(error) }
        // Also when this task was cancelled, so the next process doesn't have to wait.
        await Task { try? await store.release(lease) }.value
        if case .failure(StoreError.leaseLost) = done { return nil }
        return try done.get()
    }
}
