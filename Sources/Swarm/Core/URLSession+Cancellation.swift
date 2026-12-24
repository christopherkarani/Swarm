// URLSession+Cancellation.swift
// Swarm Framework
//
// Loading requests in a way that can be cancelled safely on Linux.

import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

package extension URLSession {
    /// Loads `request`, like `data(for:)`, without its deadlock on Linux.
    ///
    /// Use this instead of `data(for:)` everywhere in Swarm. On Linux,
    /// swift-corelibs-foundation runs the `data(for:)` cancellation handler
    /// (which waits for the session's work queue) while the Swift runtime holds
    /// the task's status lock. If the response is finishing on that queue at the
    /// same moment, resuming the request needs the same lock and the process
    /// hangs. Agent timeouts cancel requests, so a busy server gets there quickly.
    func loadData(for request: URLRequest) async throws -> (Data, URLResponse) {
        #if canImport(FoundationNetworking)
        let call = URLDataCall()
        return try await withTaskCancellationHandler {
            try await call.load(request, session: self)
        } onCancel: {
            call.cancel()
        }
        #else
        return try await data(for: request)
        #endif
    }
}

extension URLSessionTask {
    /// Cancels on a background queue.
    ///
    /// On Linux, `cancel()` waits for the session's work queue. Call this from a
    /// task cancellation handler, which must not wait.
    func cancelWithoutWaiting() {
        let task = UncheckedURLSessionTask(value: self)
        DispatchQueue.global(qos: .utility).async {
            task.value.cancel()
        }
    }
}

/// `URLSessionTask` is thread-safe, but not marked `Sendable` on every platform.
private struct UncheckedURLSessionTask: @unchecked Sendable {
    let value: URLSessionTask
}

/// One request whose caller is resumed exactly once.
///
/// ``cancel()`` resumes the caller itself and stops the transfer on another
/// queue, so it never waits for URLSession.
///
/// Unchecked `Sendable` by lock discipline: every access holds `lock`.
final class URLDataCall: @unchecked Sendable {
    /// Loads `request`. A call that was cancelled before sends nothing.
    func load(_ request: URLRequest, session: URLSession) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            let task = session.dataTask(with: request) { data, response, error in
                if let error {
                    self.finish(.failure(error))
                } else if let response {
                    self.finish(.success((data ?? Data(), response)))
                } else {
                    self.finish(.failure(URLError(.badServerResponse)))
                }
            }
            let isCancelled = lock.withLock {
                self.task = task
                self.continuation = continuation
                return self.isCancelled
            }
            if isCancelled || Task.isCancelled {
                cancel()
            } else {
                task.resume()
            }
        }
    }

    /// Fails the caller with `CancellationError` now and stops the transfer.
    func cancel() {
        let task = lock.withLock { () -> URLSessionDataTask? in
            isCancelled = true
            return self.task
        }
        finish(.failure(CancellationError()))
        task?.cancelWithoutWaiting()
    }

    /// Resumes the caller with `result` unless it was already resumed.
    private func finish(_ result: Result<(Data, URLResponse), Error>) {
        let continuation = lock.withLock { () -> CheckedContinuation<(Data, URLResponse), Error>? in
            guard let current = self.continuation else { return nil }
            self.continuation = nil
            self.task = nil
            return current
        }
        continuation?.resume(with: result)
    }

    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var continuation: CheckedContinuation<(Data, URLResponse), Error>?
    private var isCancelled = false
}
