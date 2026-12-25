// OpenAICompatibleTypedWireTests.swift
// Swarm Framework
//
// Direct tests for the typed Codable wire boundary: one throwing decode per
// payload on the way in, typed `Encodable` values on the way out.

import Foundation
import Testing
@testable import Swarm

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite("OpenAI-compatible typed wire boundary", .serialized)
struct OpenAICompatibleTypedWireBoundaryTests {
    private let endpoint = URL(string: "https://api.example.test/v1")!

    @Test("Wire chunk decodes leniently from raw data")
    func wireChunkDecodesLeniently() throws {
        let wire = try JSONDecoder().decode(
            OpenAICompatibleWire.Chunk.self,
            from: Data(
                """
                {"id":"x","choices":[{"finish_reason":"eos_token",\
                "delta":{"role":"assistant","content":"hi"},"future":1}],\
                "usage":{"prompt_tokens":1,"completion_tokens":1},\
                "future_top_level":{}}
                """.utf8
            )
        )
        #expect(wire.id == "x")
        #expect(wire.choices.count == 1)
        #expect(wire.choices[0].index == nil)
        #expect(wire.choices[0].finishReason == "eos_token")
        #expect(wire.choices[0].delta?.content == "hi")
        #expect(wire.usage?.promptTokens == 1)
        #expect(wire.usage?.completionTokens == 1)
        #expect(wire.error == nil)
    }

    @Test("Wire chunk requires a JSON object")
    func wireChunkRejectsNonObject() {
        for payload in ["[1,2]", #""str""#, "5", "null", "not-json"] {
            #expect(throws: (any Error).self, "payload: \(payload)") {
                try JSONDecoder().decode(
                    OpenAICompatibleWire.Chunk.self,
                    from: Data(payload.utf8)
                )
            }
        }
    }

    @Test("Chunk decoding applies the offset fallback")
    func chunkDecodingAppliesOffsetFallback() throws {
        let chunk = try OpenAICompatibleChatChunk(decoding: Data(
            #"{"choices":[{"delta":{"content":"a"}},{"index":5,"delta":{"content":"b"}}]}"#.utf8
        ))
        #expect(chunk.choices.count == 2)
        #expect(chunk.choices[0].index == 0)
        #expect(chunk.choices[1].index == 5)
    }

    @Test("Chunk init from wire maps every field")
    func chunkInitFromWire() throws {
        let wire = try JSONDecoder().decode(
            OpenAICompatibleWire.Chunk.self,
            from: Data(
                """
                {"id":"c","choices":[{"index":2,"message":{"role":"assistant",\
                "content":"hi","tool_calls":[{"index":4,"id":"k","function":\
                {"name":"f","arguments":"{}"},"extra_content":{"google":\
                {"thought_signature":"s"}}}]},"finish_reason":"stop"}],\
                "usage":{"prompt_tokens":3,"completion_tokens":6},\
                "error":{"message":"late"}}
                """.utf8
            )
        )
        let chunk = OpenAICompatibleChatChunk(wire: wire)
        #expect(chunk.id == "c")
        #expect(chunk.choices.first?.index == 2)
        #expect(chunk.choices.first?.message?.content == "hi")
        let call = try #require(chunk.choices.first?.message?.toolCalls.first)
        #expect(call.index == 4)
        #expect(call.id == "k")
        #expect(call.name == "f")
        #expect(call.arguments == "{}")
        #expect(call.thoughtSignature == "s")
        #expect(chunk.usage == TokenUsage(inputTokens: 3, outputTokens: 6))
        #expect(chunk.errorMessage == "late")
    }

    @Test("Request body carries exactly the reasoning effort that is set and enabled", arguments: [
        (ReasoningConfig(effort: .low), "low"),
        (ReasoningConfig(effort: .medium), "medium"),
        (ReasoningConfig(effort: .high), "high"),
        (ReasoningConfig(effort: .minimal), "minimal"),
        (ReasoningConfig(effort: .xhigh), "xhigh"),
        (ReasoningConfig(effort: .high, enabled: true), "high"),
        (ReasoningConfig(effort: ReasoningEffort.none), nil),
        (nil, nil),
        (ReasoningConfig(maxTokens: 1024), nil),
        (ReasoningConfig(effort: .high, enabled: false), nil),
        (ReasoningConfig(effort: .low, enabled: false), nil),
        (ReasoningConfig(effort: ReasoningEffort.none, enabled: false), nil),
    ] as [(ReasoningConfig?, String?)])
    func requestBodyReasoningEffort(_ reasoning: ReasoningConfig?, _ expected: String?) throws {
        var options = InferenceOptions.default
        options.reasoning = reasoning
        let body: OpenAICompatibleWire.Request = try OpenAICompatibleCodec.requestBody(
            configuration: .init(baseURL: endpoint, model: "gpt-test"),
            messages: [.user("hi")],
            tools: [],
            options: options,
            stream: false,
            structuredOutput: nil
        )
        #expect(body.reasoningEffort == expected)
        let json = String(decoding: try OpenAICompatibleWire.encode(body), as: UTF8.self)
        let effort = expected.map { #""reasoning_effort":"\#($0)","# } ?? ""
        #expect(
            json == #"{"messages":[{"content":"hi","role":"user"}],"model":"gpt-test",\#(effort)"temperature":1}"#
        )
    }

    @Test("Non-object structured schema throws invalidInput")
    func nonObjectSchemaThrows() {
        #expect(throws: AgentError.self) {
            try OpenAICompatibleCodec.encodeResponseFormat(
                StructuredOutputRequest(
                    format: .jsonSchema(name: "Bad", schemaJSON: "[1,2]")
                )
            )
        }
        do {
            _ = try OpenAICompatibleCodec.encodeResponseFormat(
                StructuredOutputRequest(
                    format: .jsonSchema(name: "Bad", schemaJSON: "not-json")
                )
            )
            Issue.record("expected invalidInput")
        } catch let error as AgentError {
            guard case let .invalidInput(reason) = error else {
                Issue.record("expected invalidInput, got \(error)")
                return
            }
            #expect(reason == "Structured output JSON schema is not a JSON object")
        } catch {
            Issue.record("expected AgentError, got \(error)")
        }
    }
}
