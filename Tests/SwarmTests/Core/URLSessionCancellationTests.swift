// URLSessionCancellationTests.swift
// SwarmTests
//
// Requests that are cancelled while their reply arrives.

#if os(macOS) || os(Linux)
import Foundation
@testable import Swarm
import Testing

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Uses a real server. A `URLProtocol` mock replies on other queues than a
/// transfer does, and the race is between those queues.
@Suite("Cancelling URL requests", .serialized, .timeLimit(.minutes(1)))
struct URLSessionCancellationTests {
    private static func ping(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data(#"{"jsonrpc":"2.0","id":"1","method":"tools/list"}"#.utf8)
        return request
    }

    @Test("Returns the body and the response")
    func loads() async throws {
        try await MCPFixtureSupport.withHTTPServer { url in
            let (data, response) = try await URLSession.shared.loadData(for: Self.ping(url))

            #expect(String(decoding: data, as: UTF8.self).contains("echo"))
            #expect((response as? HTTPURLResponse)?.statusCode == 200)
        }
    }

    /// On Linux, `URLSession.data(for:)` hung the process in about one of three
    /// runs of this test.
    @Test("Cancelling while the reply arrives neither hangs nor resumes twice")
    func cancelRace() async throws {
        try await MCPFixtureSupport.withHTTPServer { url in
            let request = Self.ping(url)
            let session = URLSession(configuration: .ephemeral)
            await withTaskGroup(of: Void.self) { group in
                for _ in 0 ..< 8 {
                    group.addTask {
                        for _ in 0 ..< 200 {
                            let load = Task { try await session.loadData(for: request) }
                            try? await Task.sleep(for: .microseconds(Int.random(in: 0 ... 4000)))
                            load.cancel()
                            _ = await load.result
                        }
                    }
                }
            }
        }
    }

    @Test("A request in a cancelled task is not sent")
    func alreadyCancelled() async throws {
        let request = Self.ping(URL(string: "http://127.0.0.1:9/")!)
        let load = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await URLSession.shared.loadData(for: request)
        }

        await #expect(throws: CancellationError.self) { try await load.value }
    }
}
#endif
