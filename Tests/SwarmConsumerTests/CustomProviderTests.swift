import Foundation
import Swarm
import Testing

@Tool("Repeats text")
private struct EchoTool {
    @Parameter("The text")
    var text: String

    func execute() async throws -> String {
        text
    }
}

/// Answers with one tool call and then with text, in three pieces when it streams.
private struct StreamingModel: InferenceProvider {
    let capabilities: InferenceProviderCapabilities = [.conversationMessages, .nativeToolCalling, .streamingToolCalls]

    func generate(messages _: [InferenceMessage], options _: InferenceOptions) async throws -> String {
        "not streamed"
    }

    func generateWithToolCalls(
        messages _: [InferenceMessage],
        tools _: [ToolSchema],
        options _: InferenceOptions
    ) async throws -> InferenceResponse {
        InferenceResponse(content: "not streamed", finishReason: .completed)
    }

    func streamWithToolCalls(
        messages: [InferenceMessage],
        tools _: [ToolSchema],
        options _: InferenceOptions
    ) -> AsyncThrowingStream<InferenceStreamUpdate, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.usage(TokenUsage(inputTokens: 10, outputTokens: 5)))
            if messages.contains(where: { $0.role == .tool }) {
                for piece in ["one ", "two ", "three"] {
                    continuation.yield(.outputChunk(piece))
                }
            } else {
                continuation.yield(.toolCallsCompleted([.init(id: "1", name: "echo", arguments: ["text": "hi"])]))
            }
            continuation.finish()
        }
    }
}

/// Doesn't stream, so Swarm delivers each finished turn in one piece.
private struct PlainModel: InferenceProvider {
    var capabilities: InferenceProviderCapabilities = [.conversationMessages, .nativeToolCalling]

    func generate(messages _: [InferenceMessage], options _: InferenceOptions) async throws -> String {
        "unused"
    }

    func generateWithToolCalls(
        messages: [InferenceMessage],
        tools _: [ToolSchema],
        options _: InferenceOptions
    ) async throws -> InferenceResponse {
        let usage = TokenUsage(inputTokens: 10, outputTokens: 5)
        if messages.contains(where: { $0.role == .tool }) {
            return InferenceResponse(content: "done", finishReason: .completed, usage: usage)
        }
        return InferenceResponse(
            toolCalls: [.init(id: "1", name: "echo", arguments: ["text": "hi"])],
            finishReason: .toolCall,
            usage: usage
        )
    }
}

private struct SilentObserver: AgentObserver {}

@Suite("A provider written by an app")
struct CustomProviderTests {
    @Test("The agent streams from the provider's own stream method")
    func streams() async throws {
        let agent = try Agent("Use echo.", provider: StreamingModel()) { EchoTool() }

        var tokens: [String] = []
        for try await event in agent.stream("Go") {
            if case .output(.token(let token)) = event {
                tokens.append(token)
            }
        }

        #expect(tokens == ["one ", "two ", "three"])
    }

    @Test("Token usage is the same with and without an observer", arguments: [false, true])
    func usage(declaresStreaming: Bool) async throws {
        var model = PlainModel()
        if declaresStreaming {
            model.capabilities.insert(.streamingToolCalls)
        }
        let agent = try Agent("Use echo.", provider: model) { EchoTool() }

        let quiet = try await agent.run("Go")
        let observed = try await agent.run("Go", observer: SilentObserver())

        #expect(quiet.tokenUsage?.totalTokens == 30)
        #expect(observed.tokenUsage?.totalTokens == 30)
    }
}
