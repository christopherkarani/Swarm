// OpenAICompatibleStreamingSession.swift
// Swarm Framework
//
// Response bodies as they arrive, for platforms without `URLSession.bytes(for:)`.

#if canImport(FoundationNetworking)
import Foundation
import FoundationNetworking

/// Delivers response bodies chunk by chunk on Linux.
///
/// swift-corelibs-foundation has no reliable `URLSession.bytes(for:)`, and
/// `data(for:)` returns only after the whole body arrived. Data-task delegate
/// callbacks come as the server sends.
///
/// The requests of one provider share a `URLSession`, so an agent loop reuses
/// its connection. The session ends with this object.
final class OpenAICompatibleStreamingSession: Sendable {
    enum Event: Sendable {
        case response(URLResponse)
        case data(Data)
    }

    /// - Parameter session: Supplies the configuration. A `URLSession` takes a
    ///   delegate only when it is created, so its requests run on a new one.
    init(matching session: URLSession) {
        router = Router()
        self.session = URLSession(configuration: session.configuration, delegate: router, delegateQueue: nil)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    /// Sends `request`. The transfer stops when the stream is dropped or its
    /// consumer is cancelled.
    func events(for request: URLRequest) -> AsyncThrowingStream<Event, Error> {
        let (stream, continuation) = AsyncThrowingStream<Event, Error>.makeStream(bufferingPolicy: .unbounded)
        let task = session.dataTask(with: request)
        let id = task.taskIdentifier
        router.add(continuation, for: id)
        continuation.onTermination = { [router] _ in
            // `nil` once the transfer has completed on its own.
            if router.remove(id) != nil {
                task.cancelWithoutWaiting()
            }
        }
        task.resume()
        return stream
    }

    private let router: Router
    private let session: URLSession

    /// Sends each callback to the stream of its request.
    ///
    /// Unchecked `Sendable` by lock discipline: every access holds `lock`.
    private final class Router: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        typealias Continuation = AsyncThrowingStream<Event, Error>.Continuation

        func add(_ continuation: Continuation, for id: Int) {
            lock.withLock { continuations[id] = continuation }
        }

        func remove(_ id: Int) -> Continuation? {
            lock.withLock { continuations.removeValue(forKey: id) }
        }

        func urlSession(
            _: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            continuation(for: dataTask)?.yield(.response(response))
            completionHandler(.allow)
        }

        func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            continuation(for: dataTask)?.yield(.data(data))
        }

        func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            remove(task.taskIdentifier)?.finish(throwing: error)
        }

        private func continuation(for task: URLSessionTask) -> Continuation? {
            lock.withLock { continuations[task.taskIdentifier] }
        }

        private let lock = NSLock()
        private var continuations: [Int: Continuation] = [:]
    }
}
#endif
