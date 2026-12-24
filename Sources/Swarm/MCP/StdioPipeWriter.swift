// StdioPipeWriter.swift
// Swarm Framework
//
// Writes to the stdin of a child process that may be gone or not reading.

import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Android)
import Android
#endif

/// Writes to a pipe in order, on a queue of its own.
///
/// A pipe write has two traps. When the reader is gone, the system sends
/// `SIGPIPE`, which ends the whole app before any error is thrown. And when the
/// reader doesn't read, the write waits, which on an actor would also stop the
/// timeout that is meant to end the wait.
///
/// Unchecked `Sendable`: `handle` is only used on `queue`.
final class StdioPipeWriter: @unchecked Sendable {
    init(handle: FileHandle) {
        self.handle = handle
        #if canImport(Darwin)
        _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
        #endif
    }

    /// Queues `data`. Calls `onFailure` when the reader is gone.
    func write(_ data: Data, onFailure: @escaping @Sendable (any Error) -> Void) {
        queue.async { [handle] in
            do {
                try Self.withoutBrokenPipeSignal {
                    try handle.write(contentsOf: data)
                }
            } catch {
                onFailure(error)
            }
        }
    }

    /// Closes the pipe after the writes that are already queued.
    func close() {
        queue.async { [handle] in
            try? handle.close()
        }
    }

    /// Turns `SIGPIPE` into the `EPIPE` error of the write.
    ///
    /// Darwin has a flag for that on the file descriptor. Elsewhere the signal
    /// goes to the writing thread, so it is blocked there and then discarded.
    private static func withoutBrokenPipeSignal(_ write: () throws -> Void) throws {
        #if canImport(Darwin)
        try write()
        #else
        var brokenPipe = sigset_t()
        var previous = sigset_t()
        sigemptyset(&brokenPipe)
        sigaddset(&brokenPipe, SIGPIPE)
        pthread_sigmask(SIG_BLOCK, &brokenPipe, &previous)
        defer { pthread_sigmask(SIG_SETMASK, &previous, nil) }
        do {
            try write()
        } catch {
            var noWait = timespec()
            _ = sigtimedwait(&brokenPipe, nil, &noWait)
            throw error
        }
        #endif
    }

    private let handle: FileHandle
    private let queue = DispatchQueue(label: "com.swarm.mcp.stdio-writer")
}
