// StdioMCPServerLivenessTests.swift
// SwarmTests
//
// What happens to requests when the child process stops reading or goes away.

#if os(macOS) || os(Linux)
import Foundation
@testable import Swarm
import Testing

@Suite("StdioMCPServer with a server that stops working", .serialized, .timeLimit(.minutes(1)))
struct StdioMCPServerLivenessTests {
    /// Answers `initialize`, then runs `afterwards`.
    private func server(afterwards: String, timeout: TimeInterval) throws -> StdioMCPServer {
        let script = """
        import json, os, sys, time
        request = json.loads(sys.stdin.readline())
        print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "result": {
            "protocolVersion": "\(MCPProtocolVersion.current)",
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "fragile", "version": "1"},
        }}), flush=True)
        \(afterwards)
        """
        return try StdioMCPServer(
            command: MCPFixtureSupport.requirePython3(),
            arguments: ["-c", script],
            name: "fragile",
            timeout: timeout
        )
    }

    @Test("A request to a server that closed its input fails at once")
    func closedInput() async throws {
        let server = try server(afterwards: "sys.stdin.readline(); os.close(0); time.sleep(30)", timeout: 20)
        defer { Task { try? await server.close() } }
        _ = try await server.initialize()
        try await Task.sleep(for: .milliseconds(300))

        let start = ContinuousClock.now
        await #expect(throws: MCPError.self) {
            _ = try await server.listTools()
        }
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test("A server that doesn't read a large request can't hold up its timeout")
    func fullPipe() async throws {
        let server = try server(afterwards: "time.sleep(30)", timeout: 1)
        defer { Task { try? await server.close() } }
        _ = try await server.initialize()

        let start = ContinuousClock.now
        await #expect(throws: MCPError.self) {
            _ = try await server.callTool(
                name: "echo",
                arguments: ["text": .string(String(repeating: "a", count: 1_000_000))]
            )
        }
        #expect(ContinuousClock.now - start < .seconds(10))
    }

    /// Without protection, this write ends the test process with `SIGPIPE`.
    @Test("Writing to a pipe without a reader reports an error")
    func brokenPipe() async throws {
        let pipe = Pipe()
        try pipe.fileHandleForReading.close()
        let writer = StdioPipeWriter(handle: pipe.fileHandleForWriting)
        defer { writer.close() }

        let failed = await withCheckedContinuation { continuation in
            writer.write(Data("hello\n".utf8)) { _ in continuation.resume(returning: true) }
        }

        #expect(failed)
    }
}
#endif
