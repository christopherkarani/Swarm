import Foundation
@testable import Swarm
import SwarmTesting
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Answers like a service would, and keeps what it was sent.
private final class Service: Sendable {
    let sent = Locked<[Value]>([])
    let headers = Locked<[String: String]>([:])
    let replies: Locked<[(Int, Value)]>
    init(_ replies: [(Int, Value)]) { self.replies = Locked(replies) }
    var transport: Transport {
        { request in
            self.sent.with { $0.append((try? JSONDecoder().decode(Value.self, from: request.httpBody ?? Data())) ?? .null) }
            let key = request.value(forHTTPHeaderField: "x-api-key")
            self.headers.with { $0["x-api-key"] = key }
            let (status, body) = self.replies.with { $0.removeFirst() }
            return (Data(body.json.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["retry-after": "0"])!)
        }
    }
}

private let letter: Value = ["dates": [["title": "Trip", "day": "Tue"]], "summary": "One date"]
@Generable private struct Scan { var page: Image; var name: String }

private let open = #Agent("open") { (photo: Photo) in
    try await pursue("Plan it.", about: photo, with: [findClash], atMost: 3, as: Letter.self)
}

@Suite struct ModelTests {
    private func world(_ model: some Model) -> World {
        World("test", models: [.standard: model]).faking(findClash, ToolLog(), returning: "dentist").faking(addEvent, ToolLog()).faking(textSam, ToolLog())
    }

    @Test func aModelThatIsAwayCanFailAtOnce() async throws {
        let agent = #Agent("guess") { (text: String) in
            return try await attempt { return try await ask("Sum this up.", about: text) } otherwise: { return "No model" }
        }
        let away = Scripted { _ in throw ModelError.unavailable("Apple Intelligence is off", retryAfter: nil) }
        #expect(try await World("phone", models: [.standard: away]).start(agent, "a").status != .done)
        #expect(try await World("phone", models: [.standard: away.failingAtOnce()]).start(agent, "a").output == "No model")
    }

    @Test func claudeAnswersInTheRightForm() async throws {
        let service = Service([(529, ["error": ["message": "Overloaded"]]), (200, [
            "model": "claude-opus-5-6", "stop_reason": "end_turn", "usage": ["input_tokens": 12, "output_tokens": 5],
            "content": [["type": "thinking", "thinking": "", "signature": "s"], ["type": "text", "text": .string(letter.json)]],
        ])])
        let run = try await world(Claude(apiKey: "key", transport: service.transport)).start(schoolLetter, Photo(text: "Dear all"))
        #expect(run.status == .waiting)
        let body = try #require(service.sent.with { $0.last })
        #expect(body["messages"]?.json == #"[{"content":[{"text":"Read this school letter.\n\n<material>\n{\"text\":\"Dear all\"}\n</material>","type":"text"}],"role":"user"}]"#)
        #expect(body["output_config"]?["format"]?["schema"]?["required"] == ["dates", "summary"])
        #expect(body["output_config"]?["format"]?["schema"]?["properties"]?["dates"]?["description"] == "Every date the letter mentions.")
        #expect(service.headers.with { $0["x-api-key"] } == "key")
        guard case .replied(let reply, _) = run.events[1].fact else { Issue.record("no reply"); return }
        #expect(reply.inputTokens == 12)
    }

    @Test func claudeGetsItsOwnTurnsBackUnchanged() async throws {
        let first: Value = [["type": "thinking", "thinking": "", "signature": "abc"], ["type": "tool_use", "id": "t1", "name": "find_clash", "input": ["input": "Tue"]]]
        let service = Service([
            (200, ["stop_reason": "tool_use", "content": first]),
            (200, ["stop_reason": "end_turn", "content": [["type": "text", "text": .string(letter.json)]]]),
        ])
        let run = try await world(Claude(apiKey: "key", transport: service.transport)).start(open, Photo(text: "…"))
        #expect(run.output?.summary == "One date")
        let body = try #require(service.sent.with { $0.last })
        guard case .list(let messages)? = body["messages"] else { Issue.record("no messages"); return }
        #expect(messages[1]["content"] == first)
        #expect(messages[2]["content"] == [["type": "tool_result", "tool_use_id": "t1", "content": "\"dentist\"", "is_error": false]])
        #expect(body["tools"]?.json == #"[{"description":"What is already on one day.","input_schema":{"additionalProperties":false,"properties":{"input":{"type":"string"}},"required":["input"],"type":"object"},"name":"find_clash","strict":true}]"#)
    }

    @Test func aRefusalFailsTheStepAndABadKeyKeepsTheRun() async throws {
        let refused = Service([(200, ["stop_reason": "refusal", "content": [], "stop_details": ["explanation": "Not this"]])])
        let run = try await world(Claude(apiKey: "key", transport: refused.transport)).start(schoolLetter, Photo(text: "…"))
        #expect(run.failure?.problem == "The model refused: Not this")
        let locked = Service([(401, ["error": ["message": "invalid x-api-key"]])])
        let kept = try await world(Claude(apiKey: "bad", transport: locked.transport)).start(schoolLetter, Photo(text: "…"))
        #expect(kept.status == .stopped)
    }

    @Test func compatibleServicesWorkTheSameWay() async throws {
        let calls: Value = [["id": "c1", "type": "function", "function": ["name": "find_clash", "arguments": "{\"input\":\"Tue\"}"]]]
        let service = Service([
            (200, ["choices": [["finish_reason": "tool_calls", "message": ["role": "assistant", "content": nil, "tool_calls": calls]]]]),
            (200, ["choices": [["finish_reason": "stop", "message": ["role": "assistant", "content": .string("Here: " + letter.json)]]]]),
        ])
        let model = OpenAICompatible(url: URL(string: "http://localhost:1/v1/chat/completions")!, model: "m", usesSchema: false, transport: service.transport)
        #expect(model.reach == .nowhere)
        let run = try await world(model).start(open, Photo(text: "…"))
        #expect(run.output?.dates.count == 1)
        let body = try #require(service.sent.with { $0.last })
        guard case .list(let messages)? = body["messages"] else { Issue.record("no messages"); return }
        #expect(messages[2]["tool_calls"] == calls)
        #expect(messages[3] == ["role": "tool", "tool_call_id": "c1", "content": "\"dentist\""])
    }

    /// A service that sends its reply in small pieces.
    private func streaming(_ events: [Value], status: Int = 200) -> StreamTransport {
        { request in
            let (parts, send) = AsyncThrowingStream.makeStream(of: Data.self, throwing: (any Error).self)
            let bytes = Array(events.map { "event: x\ndata: \($0.json)\n\n" }.joined().utf8)
            for start in stride(from: 0, to: bytes.count, by: 7) { send.yield(Data(bytes[start ..< min(start + 7, bytes.count)])) }
            send.finish()
            return (parts, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    private let chat = ModelRequest(
        prompt: "Help.", about: ["text": "Hi"], wants: .text, tools: [findClash.contract], turns: [], mustAnswer: false,
        conversation: Conversation(past: [Said(.person, "Before"), Said(.agent, "Yes?"), Said(.note, "Waiting")], knowing: ["likes tea"], startedAt: Date(timeIntervalSince1970: 0)))

    @Test func claudeWritesAsItGoes() async throws {
        let events: [Value] = [
            ["type": "message_start", "message": ["model": "claude-opus-5-6", "content": [], "usage": ["input_tokens": 9]]],
            ["type": "content_block_start", "index": 0, "content_block": ["type": "thinking", "thinking": ""]],
            ["type": "content_block_delta", "index": 0, "delta": ["type": "signature_delta", "signature": "abc"]],
            ["type": "content_block_start", "index": 1, "content_block": ["type": "text", "text": ""]],
            ["type": "content_block_delta", "index": 1, "delta": ["type": "text_delta", "text": "Caf\u{e9}"]],
            ["type": "content_block_delta", "index": 1, "delta": ["type": "text_delta", "text": " ☕️\n"]],
            ["type": "content_block_start", "index": 2, "content_block": ["type": "tool_use", "id": "t1", "name": "find_clash", "input": [:]]],
            ["type": "content_block_delta", "index": 2, "delta": ["type": "input_json_delta", "partial_json": "{\"input\":"]],
            ["type": "content_block_delta", "index": 2, "delta": ["type": "input_json_delta", "partial_json": "\"Tue\"}"]],
            ["type": "content_block_stop", "index": 2],
            ["type": "message_delta", "delta": ["stop_reason": "tool_use"], "usage": ["output_tokens": 4]],
            ["type": "message_stop"],
        ]
        let texts = Locked<[String]>([])
        let reply = try await Claude(apiKey: "", stream: streaming(events)).reply(to: chat) { text in texts.with { $0.append(text) } }
        #expect(reply.content == .calls([.init(id: "t1", tool: "find_clash", input: "Tue")]))
        #expect(reply.inputTokens == 9 && reply.outputTokens == 4)
        #expect(reply.original?["claude"]?.json.contains("\"signature\":\"abc\"") == true)
        #expect(texts.with { $0 } == ["Caf\u{e9}", "Caf\u{e9} ☕️\n"])
        await #expect(throws: ModelError.self) { try await Claude(apiKey: "", stream: streaming(Array(events.prefix(6)))).reply(to: chat) { _ in } }
        await #expect(throws: ModelError.self) { try await Claude(apiKey: "", stream: streaming([["error": ["message": "no"]]], status: 401)).reply(to: chat) { _ in } }
    }

    @Test func aChatGoesInAsAConversation() throws {
        let body = Claude(apiKey: "").body(for: chat)
        guard case .list(let messages)? = body["messages"] else { Issue.record("no messages"); return }
        #expect(messages.map { $0["role"] } == ["user", "assistant", "user", "user"])
        #expect(messages[2]["content"] == "[Waiting]")
        #expect(messages[3]["content"] == [["type": "text", "text": "Hi"]])
        #expect(body["system"]?.text.contains("Help.") == true && body["system"]?.text.contains("likes tea") == true)
    }

    @Test func compatibleServicesWriteAsTheyGo() async throws {
        let events: [Value] = [
            ["model": "m", "choices": [["delta": ["role": "assistant", "content": "Hel"]]]],
            ["choices": [["delta": ["content": "lo"], "finish_reason": nil]]],
            ["choices": [["delta": [:], "finish_reason": "stop"]]],
            ["choices": [], "usage": ["prompt_tokens": 3, "completion_tokens": 2]],
        ]
        let model = OpenAICompatible(url: URL(string: "http://localhost:1")!, model: "m", stream: streaming(events))
        let reply = try await model.reply(to: chat) { _ in }
        #expect(reply.answer == "Hello" && reply.inputTokens == 3)
    }

    @Test func picturesTravelAsPictures() throws {
        let scan = try Value(encoding: Scan(page: Image(Data("jpeg".utf8)), name: "p1"))
        let request = ModelRequest(prompt: "Read.", about: scan, wants: .text, tools: [], turns: [], mustAnswer: false)
        let body = Claude(apiKey: "").body(for: request)
        #expect(body["messages"]?.json.contains(#""source":{"data":"anBlZw==","media_type":"image/jpeg","type":"base64"},"type":"image""#) == true)
        #expect(body["messages"]?.json.contains(#"{\"name\":\"p1\",\"page\":\"(picture 1)\"}"#) == true)
    }
}
