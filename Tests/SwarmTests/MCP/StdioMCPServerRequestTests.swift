// StdioMCPServerRequestTests.swift
// SwarmTests
//
// Request handling of the stdio MCP transport against small /bin/sh servers.

import Foundation
@testable import Swarm
import Testing

#if os(macOS) || os(Linux)
    @Suite("StdioMCPServer requests", .serialized, .timeLimit(.minutes(1)))
    struct StdioMCPServerRequestTests {
        @Test("Short replies arrive while the server keeps its output open")
        func shortRepliesArrive() async throws {
            let server = try makeServer(Self.answerInitialize + Self.readRequest + Self.reply(#"{"tools":[]}"#) + Self.idle)
            defer { Task { try? await server.close() } }

            _ = try await server.initialize()
            #expect(try await server.listTools().isEmpty)
        }

        @Test("A reply split inside a character is put back together")
        func splitReplyIsJoined() async throws {
            // "é" is the bytes 303 251; the server sends them apart.
            let server = try makeServer(
                Self.answerInitialize + Self.readRequest + #"""
                printf '{"jsonrpc":"2.0","id":"%s","result":{"content":[{"type":"text","text":"caf\303' "$id"
                sleep 0.2
                printf '\251"}]}}\n{"jsonrpc":"2.0","method":"notifications/message"}\n'

                """# + Self.idle
            )
            defer { Task { try? await server.close() } }

            _ = try await server.initialize()
            #expect(try await server.callTool(name: "echo", arguments: [:]) == .string("café"))
        }

        @Test("Cancelling an unanswered request ends it")
        func cancellingUnansweredRequestEndsIt() async throws {
            let server = try makeServer(Self.answerInitialize + Self.idle)
            _ = try await server.initialize()

            let request = Task { try await server.listTools() }
            try await Task.sleep(for: .milliseconds(200))
            request.cancel()
            try await expectCancellation(of: request, on: server)
        }

        @Test("A request cancelled before it is sent ends")
        func requestCancelledBeforeSendingEnds() async throws {
            let server = try makeServer(Self.answerInitialize + Self.idle)
            _ = try await server.initialize()

            let request = Task {
                while !Task.isCancelled {
                    await Task.yield()
                }
                return try await server.listTools()
            }
            request.cancel()
            try await expectCancellation(of: request, on: server)
        }

        @Test("An unanswered request times out")
        func unansweredRequestTimesOut() async throws {
            let server = try makeServer(Self.idle, timeout: 0.3)
            defer { Task { try? await server.close() } }

            do {
                _ = try await server.initialize()
                Issue.record("Expected a timeout")
            } catch let error as MCPError {
                #expect(error.message.contains("Timed out"), "\(error.message)")
            }
        }

        @Test("Writing to a server that closed its input throws")
        func writingToClosedInputThrows() async throws {
            let server = try makeServer(
                Self.answerInitialize + "exec 0<&-\necho closed >&2\nexec sleep 30\n"
            )
            defer { Task { try? await server.close() } }

            _ = try await server.initialize()
            while await !server.stderrLog.contains("closed") {
                try await Task.sleep(for: .milliseconds(20))
            }
            for _ in 0 ..< 2 {
                do {
                    _ = try await server.listTools()
                    Issue.record("Expected the write to fail")
                } catch let error as MCPError {
                    #expect(error.message.contains("Failed to write"), "\(error.message)")
                }
            }
        }

        #if os(Linux)
            @Test("The reader lets go of the pipe when its consumer stops")
            func readerEndsWhenConsumerStops() async throws {
                let server = try makeServer(Self.idle)
                let pipe = Pipe()
                let stream = await server.makeDataStream(from: pipe.fileHandleForReading)
                let consumer = Task {
                    for await _ in stream {}
                }
                consumer.cancel()
                await consumer.value
                try pipe.fileHandleForReading.close()

                // The write end reports POLLERR once nobody holds the read end.
                var writer = pollfd(fd: pipe.fileHandleForWriting.fileDescriptor, events: 0, revents: 0)
                #expect(poll(&writer, 1, 5000) == 1)
            }

            @Test("The reader ends at end of file")
            func readerEndsAtEndOfFile() async throws {
                let server = try makeServer(Self.idle)
                let pipe = Pipe()
                let stream = await server.makeDataStream(from: pipe.fileHandleForReading)
                try pipe.fileHandleForWriting.write(contentsOf: Data("last".utf8))
                try pipe.fileHandleForWriting.close()

                var received = Data()
                for await chunk in stream {
                    received.append(chunk)
                }
                #expect(received == Data("last".utf8))
            }
        #endif

        // MARK: Private

        /// Reads one request line and stores its id in `$id`.
        private static let readRequest = #"""
        read -r line
        id=${line#*\"id\":\"}
        id=${id%%\"*}

        """#

        private static let answerInitialize = readRequest + reply(
            #"{"protocolVersion":"\#(MCPProtocolVersion.current)","capabilities":{"tools":{}}}"#
        ) + "read -r initialized\n"

        /// Swallows requests until the client closes the pipe.
        private static let idle = "exec cat >/dev/null\n"

        private static func reply(_ result: String) -> String {
            #"printf '{"jsonrpc":"2.0","id":"%s","result":\#(result)}\n' "$id""# + "\n"
        }

        private func makeServer(_ script: String, timeout: TimeInterval = 20) throws -> StdioMCPServer {
            try StdioMCPServer(command: "/bin/sh", arguments: ["-c", script], name: "shell", timeout: timeout)
        }

        /// Expects `request` to end with `CancellationError` well before its timeout.
        ///
        /// Closes the server either way, so a request that ignores the
        /// cancellation fails the test instead of hanging it.
        private func expectCancellation(
            of request: Task<[ToolSchema], any Error>,
            on server: StdioMCPServer
        ) async throws {
            let clock = ContinuousClock()
            let start = clock.now
            let closer = Task {
                try await Task.sleep(for: .seconds(5))
                try await server.close()
            }
            let result = await request.result
            #expect(clock.now - start < .seconds(4))
            closer.cancel()
            try await server.close()
            #expect(throws: CancellationError.self) {
                _ = try result.get()
            }
        }
    }
#endif
