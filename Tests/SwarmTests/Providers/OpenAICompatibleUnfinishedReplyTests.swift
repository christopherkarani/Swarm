import Foundation
@testable import Swarm
import Testing

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Replies that were cut off, could not be read, or stopped without an end.
@Suite("OpenAI-compatible unfinished replies", .serialized, .ephemeralDefaultStores)
struct OpenAICompatibleUnfinishedReplyTests {
    // MARK: - Tool calls that must not run

    @Test("A tool call with unreadable arguments is sent back, not run", arguments: [true, false])
    func unreadableArgumentsNeverRun(streaming: Bool) async throws {
        let payments = TestRecorder<String>()
        let (result, bodies) = try await run(
            agent: payingAgent(payments),
            replies: [
                payCall(arguments: #"{"to": "alice", "amount": 2"#, finishReason: "tool_calls"),
                payCall(arguments: #"{"to": "alice", "amount": 25}"#, finishReason: "tool_calls"),
                text("Paid."),
            ],
            streaming: streaming
        )

        #expect(await payments.getAll() == ["alice 25"])
        #expect(result.output == "Paid.")
        #expect(result.toolResults.map(\.isSuccess) == [false, true])
        #expect(toolResultText(in: bodies[1])?.contains("not a complete JSON object") == true)
    }

    @Test("A tool call in a reply that hit the token limit is never run", arguments: [true, false])
    func cutOffCallsNeverRun(streaming: Bool) async throws {
        let payments = TestRecorder<String>()
        let (result, bodies) = try await run(
            agent: payingAgent(payments),
            replies: [
                payCall(arguments: #"{"to": "alice"}"#, finishReason: "length"),
                text("I could not pay."),
            ],
            streaming: streaming
        )

        #expect(await payments.getAll().isEmpty)
        #expect(result.output == "I could not pay.")
        #expect(toolResultText(in: bodies[1])?.contains("output token limit") == true)
    }

    @Test("Empty and null arguments mean a call without arguments", arguments: ["", "null", "{}", " "])
    func emptyArguments(json: String) {
        #expect(OpenAICompatibleCodec.decodeArguments(json) == [:])
    }

    @Test("Text that isn't a JSON object is not a set of arguments", arguments: ["{", "[1]", "5", "\"text\""])
    func notArguments(json: String) {
        #expect(OpenAICompatibleCodec.decodeArguments(json) == nil)
    }

    // MARK: - Streams

    @Test("A stream that stops in the middle is an error")
    func streamWithoutEnd() async throws {
        await #expect(throws: AgentError.self) {
            try await stream("""
            data: {"choices":[{"delta":{"content":"The answer is"}}]}


            """)
        }
    }

    @Test("A stream without [DONE] is complete when it has a finish reason")
    func streamWithoutDone() async throws {
        let updates = try await stream("""
        data: {"choices":[{"delta":{"content":"Hi"}}]}

        data: {"choices":[{"delta":{},"finish_reason":"stop"}]}


        """)
        #expect(updates == [.outputChunk("Hi")])
    }

    @Test("A chunk that can't be read is an error, not a gap in the text")
    func unreadableChunk() async throws {
        await #expect(throws: AgentError.self) {
            try await stream("""
            data: {"choices":[{"delta":{"content":"Take 5"}}]}

            data: {"choices":[{"delta":{"content":"0 mg

            data: {"choices":[{"delta":{},"finish_reason":"stop"}]}

            data: [DONE]


            """)
        }
    }

    @Test("A reply that hit the token limit says so", arguments: [true, false], [true, false])
    func truncatedTextIsVisible(streaming: Bool, withTool: Bool) async throws {
        let agent: @Sendable (OpenAICompatibleProvider) throws -> Agent = { provider in
            withTool
                ? try Agent("Be brief.", inferenceProvider: provider) { payTool(TestRecorder<String>()) }
                : try Agent("Be brief.", inferenceProvider: provider)
        }
        let (cutOff, _) = try await run(agent: agent, replies: [text("Once upon a", finishReason: "length")], streaming: streaming)
        #expect(cutOff.output == "Once upon a")
        #expect(cutOff.finishReason == .maxTokens)

        let (complete, _) = try await run(agent: agent, replies: [text("The end.")], streaming: streaming)
        #expect(complete.finishReason == .completed)
    }

    // MARK: - Token usage and limits

    @Test("An agent without tools reports token usage", arguments: [true, false])
    func usageWithoutTools(streaming: Bool) async throws {
        let (result, _) = try await run(
            agent: { try Agent("Be brief.", inferenceProvider: $0) },
            replies: [text("Hello.")],
            streaming: streaming
        )
        #expect(result.output == "Hello.")
        #expect(result.tokenUsage == TokenUsage(inputTokens: 10, outputTokens: 3))
    }

    @Test("Structured output without tools reports token usage")
    func usageForStructuredOutput() async throws {
        OpenAICompatibleURLProtocol.reset()
        defer { OpenAICompatibleURLProtocol.reset() }
        OpenAICompatibleURLProtocol.enqueue(json: text(#"{\"ok\":true}"#).json)
        let agent = try Agent("Be brief.", inferenceProvider: provider())
        let result = try await agent.runStructured("Is it ok?", request: StructuredOutputRequest(format: .jsonObject))
        #expect(result.agentResult.tokenUsage == TokenUsage(inputTokens: 10, outputTokens: 3))
        #expect(result.structuredOutput.usage == nil)
    }

    @Test("OpenAI gets max_completion_tokens, other servers max_tokens")
    func tokenLimitField() throws {
        func limitFields(_ configuration: OpenAICompatibleProviderConfiguration) throws -> [String] {
            let request = try OpenAICompatibleCodec.makeRequest(
                configuration: configuration,
                messages: [.user("Hi")],
                tools: [],
                options: .default.maxTokens(64),
                stream: false,
                structuredOutput: nil
            )
            let body = try OpenAICompatibleJSON.object(from: #require(request.httpBody))
            return ["max_tokens", "max_completion_tokens"].filter { body[$0] as? Int == 64 }
        }
        #expect(try limitFields(.openAI(apiKey: "test")) == ["max_completion_tokens"])
        #expect(try limitFields(.ollama(model: "llama3.2")) == ["max_tokens"])
        #expect(try limitFields(.openRouter(apiKey: "test", model: "any/model")) == ["max_tokens"])
        var azure = OpenAICompatibleProviderConfiguration.azureOpenAI(resource: "r", deployment: "d", apiKey: "test")
        #expect(try limitFields(azure) == ["max_tokens"])
        azure.tokenLimitField = .maxCompletionTokens
        #expect(try limitFields(azure) == ["max_completion_tokens"])
    }

    // MARK: - Fixture

    /// One reply, in both of the forms a server can send it.
    private struct Reply: Sendable {
        let json: String
        let sse: String
    }

    private func text(_ text: String, finishReason: String = "stop") -> Reply {
        Reply(
            json: """
            {"choices":[{"message":{"role":"assistant","content":"\(text)"},"finish_reason":"\(finishReason)"}],\
            "usage":{"prompt_tokens":10,"completion_tokens":3}}
            """,
            sse: """
            data: {"choices":[{"delta":{"content":"\(text)"}}]}

            data: {"choices":[{"delta":{},"finish_reason":"\(finishReason)"}]}

            data: {"choices":[],"usage":{"prompt_tokens":10,"completion_tokens":3}}

            data: [DONE]


            """
        )
    }

    private func payCall(arguments: String, finishReason: String) -> Reply {
        let escaped = arguments.replacingOccurrences(of: "\"", with: "\\\"")
        let call = #""tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"pay","arguments":"\#(escaped)"}}]"#
        return Reply(
            json: #"{"choices":[{"message":{"role":"assistant","content":null,\#(call)},"finish_reason":"\#(finishReason)"}]}"#,
            sse: """
            data: {"choices":[{"delta":{\(call)}}]}

            data: {"choices":[{"delta":{},"finish_reason":"\(finishReason)"}]}

            data: [DONE]


            """
        )
    }

    private func provider() -> OpenAICompatibleProvider {
        OpenAICompatibleProvider(
            configuration: .init(baseURL: URL(string: "https://api.example.test/v1")!, model: "fixture-model"),
            session: OpenAICompatibleURLProtocol.makeSession()
        )
    }

    private func stream(_ body: String) async throws -> [InferenceStreamUpdate] {
        OpenAICompatibleURLProtocol.reset()
        defer { OpenAICompatibleURLProtocol.reset() }
        OpenAICompatibleURLProtocol.enqueueSSE(body)
        var updates: [InferenceStreamUpdate] = []
        for try await update in provider().streamWithToolCalls(messages: [.user("Hi")], tools: [], options: .default) {
            updates.append(update)
        }
        return updates
    }

    /// Runs one turn against `replies` and returns the result and the request bodies.
    private func run(
        agent makeAgent: (OpenAICompatibleProvider) throws -> Agent,
        replies: [Reply],
        streaming: Bool
    ) async throws -> (result: AgentResult, bodies: [[String: Any]]) {
        OpenAICompatibleURLProtocol.reset()
        defer { OpenAICompatibleURLProtocol.reset() }
        for reply in replies {
            if streaming {
                OpenAICompatibleURLProtocol.enqueueSSE(reply.sse)
            } else {
                OpenAICompatibleURLProtocol.enqueue(json: reply.json)
            }
        }
        let agent = try makeAgent(provider())
        var result: AgentResult?
        if streaming {
            for try await event in agent.stream("Go") {
                if case let .lifecycle(.completed(completed)) = event {
                    result = completed
                }
            }
        } else {
            result = try await agent.run("Go")
        }
        let bodies = try OpenAICompatibleURLProtocol.requests.map { try OpenAICompatibleJSON.object(from: $0.body) }
        return (try #require(result), bodies)
    }

    private func payingAgent(
        _ payments: TestRecorder<String>
    ) -> (OpenAICompatibleProvider) throws -> Agent {
        { provider in try Agent("Pay people.", inferenceProvider: provider) { payTool(payments) } }
    }

    private func toolResultText(in body: [String: Any]) -> String? {
        (body["messages"] as? [[String: Any]])?
            .last { $0["role"] as? String == "tool" }?["content"] as? String
    }
}

/// A tool with defaults, which would run with them if missing arguments were ignored.
private func payTool(_ payments: TestRecorder<String>) -> FunctionTool {
    FunctionTool(
        name: "pay",
        description: "Pays someone",
        parameters: [
            ToolParameter(name: "to", description: "Payee", type: .string, isRequired: false, defaultValue: "house-account"),
            ToolParameter(name: "amount", description: "Dollars", type: .int, isRequired: false, defaultValue: 100),
        ]
    ) { arguments in
        let payment = try "\(arguments.require("to", as: String.self)) \(arguments.require("amount", as: Int.self))"
        await payments.append(payment)
        return .string("paid \(payment)")
    }
}
