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

    @Test func picturesTravelAsPictures() throws {
        let scan = try Value(encoding: Scan(page: Image(Data("jpeg".utf8)), name: "p1"))
        let request = ModelRequest(prompt: "Read.", about: scan, wants: .text, tools: [], turns: [], mustAnswer: false)
        let body = Claude(apiKey: "").body(for: request)
        #expect(body["messages"]?.json.contains(#""source":{"data":"anBlZw==","media_type":"image/jpeg","type":"base64"},"type":"image""#) == true)
        #expect(body["messages"]?.json.contains(#"{\"name\":\"p1\",\"page\":\"(picture 1)\"}"#) == true)
    }
}
