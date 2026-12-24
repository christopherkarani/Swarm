// OpenAICompatibleRequestTests.swift
// SwarmTests
//
// Request timeouts, image attachments and wrong addresses.

import Foundation
@testable import Swarm
import Testing

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var timeouts: [TimeInterval] = []

    func add(_ timeout: TimeInterval) {
        lock.withLock { timeouts.append(timeout) }
    }

    var last: TimeInterval? {
        lock.withLock { timeouts.last }
    }
}

@Suite("OpenAI-compatible requests", .serialized)
struct OpenAICompatibleRequestTests {
    private let endpoint = URL(string: "https://api.example.test/v1")!
    private let reply = #"{"choices":[{"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}]}"#

    private func provider(_ change: (inout OpenAICompatibleProviderConfiguration) -> Void = { _ in }) -> OpenAICompatibleProvider {
        var configuration = OpenAICompatibleProviderConfiguration(baseURL: endpoint, apiKey: "sk-test", model: "gpt-test")
        change(&configuration)
        return OpenAICompatibleProvider(configuration: configuration, session: OpenAICompatibleURLProtocol.makeSession())
    }

    private func recordTimeouts() -> Recorder {
        let recorder = Recorder()
        let body = Data(reply.utf8)
        OpenAICompatibleURLProtocol.reset()
        OpenAICompatibleURLProtocol.handle { request, _ in
            recorder.add(request.timeoutInterval)
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: body)
        }
        return recorder
    }

    // MARK: Timeouts

    @Test("A request in a run may take as long as the run")
    func requestFollowsAgentTimeout() async throws {
        let recorder = recordTimeouts()
        defer { OpenAICompatibleURLProtocol.reset() }
        let agent = try Agent(
            "Answer.",
            configuration: AgentConfiguration.default.timeout(.seconds(300)),
            inferenceProvider: provider()
        )

        _ = try await agent.run("Hi")

        let timeout = try #require(recorder.last)
        #expect(timeout > 290 && timeout <= 305)
    }

    @Test("requestTimeout wins over the run's timeout")
    func explicitTimeout() async throws {
        let recorder = recordTimeouts()
        defer { OpenAICompatibleURLProtocol.reset() }
        let agent = try Agent(
            "Answer.",
            configuration: AgentConfiguration.default.timeout(.seconds(300)),
            inferenceProvider: provider { $0.requestTimeout = .seconds(7) }
        )

        _ = try await agent.run("Hi")

        #expect(recorder.last == 7)
    }

    @Test("Outside a run, the default of URLRequest stays")
    func directCall() async throws {
        let recorder = recordTimeouts()
        defer { OpenAICompatibleURLProtocol.reset() }

        _ = try await provider().generate(messages: [.user("Hi")], options: .default)

        #expect(recorder.last == 60)
    }

    // MARK: Images

    @Test("Images reach the server, from memory and from a file")
    func images() async throws {
        OpenAICompatibleURLProtocol.reset()
        defer { OpenAICompatibleURLProtocol.reset() }
        OpenAICompatibleURLProtocol.enqueue(json: reply)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        try Data("file".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let agent = try Agent("Describe.", provider: provider { $0.supportsMultimodalImages = true })

        _ = try await agent.run("What is this?", attachments: [
            .init(kind: .image, mimeType: "image/png", data: Data("memory".utf8)),
            .init(kind: .image, mimeType: "image/png", fileURL: file),
        ])

        let sent = try #require(OpenAICompatibleURLProtocol.requests.last?.body)
        let body = String(decoding: sent, as: UTF8.self).replacingOccurrences(of: "\\/", with: "/")
        #expect(body.contains("data:image/png;base64,\(Data("memory".utf8).base64EncodedString())"))
        #expect(body.contains("data:image/png;base64,\(Data("file".utf8).base64EncodedString())"))
    }

    @Test("An image without data fails instead of being left out")
    func missingImage() async throws {
        OpenAICompatibleURLProtocol.reset()
        defer { OpenAICompatibleURLProtocol.reset() }
        let agent = try Agent("Describe.", provider: provider { $0.supportsMultimodalImages = true })

        do {
            _ = try await agent.run("What is this?", attachments: [
                .init(id: "photo", kind: .image, mimeType: "image/png", fileURL: URL(fileURLWithPath: "/nowhere.png")),
            ])
            Issue.record("Expected an error")
        } catch let AgentError.invalidInput(reason) {
            #expect(reason.contains("photo"))
        }
        #expect(OpenAICompatibleURLProtocol.requests.isEmpty)
    }

    @Test("The error for an unsupported image names the setting")
    func unsupportedImage() async throws {
        let agent = try Agent("Describe.", provider: provider())

        do {
            _ = try await agent.run("What is this?", attachments: [
                .init(kind: .image, mimeType: "image/png", data: Data([1])),
            ])
            Issue.record("Expected an error")
        } catch let AgentError.invalidInput(reason) {
            #expect(reason.contains("supportsMultimodalImages"))
        }
    }

    // MARK: 404

    @Test("A 404 without a model points at baseURL")
    func wrongAddress() async throws {
        OpenAICompatibleURLProtocol.reset()
        defer { OpenAICompatibleURLProtocol.reset() }
        OpenAICompatibleURLProtocol.enqueue(status: 404, body: Data("404 page not found".utf8))

        do {
            _ = try await provider().generate(messages: [.user("Hi")], options: .default)
            Issue.record("Expected an error")
        } catch let AgentError.invalidInput(reason) {
            #expect(reason.contains("https://api.example.test/v1/chat/completions"))
            #expect(reason.contains("baseURL"))
        }
    }

    @Test("A 404 about the model names the model")
    func missingModel() async throws {
        OpenAICompatibleURLProtocol.reset()
        defer { OpenAICompatibleURLProtocol.reset() }
        OpenAICompatibleURLProtocol.enqueue(
            status: 404,
            json: #"{"error":{"message":"The model `gpt-test` does not exist","code":"model_not_found"}}"#
        )

        await #expect(throws: AgentError.modelNotAvailable(model: "gpt-test")) {
            try await provider().generate(messages: [.user("Hi")], options: .default)
        }
    }
}
