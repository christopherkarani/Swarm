import Foundation

/// Asks every run in a `World` to pause at a safe point.
///
/// Work already under way gets until the deadline to finish and be saved. Nothing new starts.
/// Use it when the system is about to end the process: a server's SIGTERM, or an app's last seconds
/// in the background.
public final class StopSignal: Sendable {
    private struct State {
        var reason: String?
        var deadline = Date.distantFuture
        var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]
    }

    private let state = Locked(State())
    public init() {}

    /// - Parameter seconds: How long work under way may take. Keep it below what the system allows before it ends the process. A change that isn't finished by then is
    ///   looked up, or asked about, when the run goes on.
    public func stop(_ reason: String, within seconds: Double = 20) {
        let waiting = state.with { state -> [CheckedContinuation<Void, Never>] in
            state.reason = state.reason ?? reason
            state.deadline = min(state.deadline, Date(timeIntervalSinceNow: seconds))
            defer { state.waiting = [:] }
            return Array(state.waiting.values)
        }
        for one in waiting { one.resume() }
    }

    public var reason: String? { state.with { $0.reason } }

    /// Returns when the time to finish is over, or when the task is cancelled.
    func deadline() async {
        if reason == nil {
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let now = state.with { state -> Bool in
                        if state.reason != nil || Task.isCancelled { return true }
                        state.waiting[id] = continuation
                        return false
                    }
                    if now { continuation.resume() }
                }
            } onCancel: {
                state.with { $0.waiting.removeValue(forKey: id) }?.resume()
            }
        }
        let left = state.with { $0.deadline.timeIntervalSinceNow }
        if left > 0, !Task.isCancelled { try? await Task.sleep(for: .seconds(min(left, 86400))) }
    }
}

/// A value behind a lock.
package final class Locked<State>: @unchecked Sendable { // The lock guards every use of `state`.
    private let lock = NSLock()
    private var state: State
    package init(_ state: State) { self.state = state }
    package func with<Result>(_ body: (inout State) throws -> Result) rethrows -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try body(&state)
    }
}
