import Foundation

/// Any service with an OpenAI-style chat completions address, in the cloud or on your own machine.
///
/// ```swift
/// let local = OpenAICompatible(url: URL(string: "http://localhost:11434/v1/chat/completions")!, model: "qwen3")
/// ```
public struct OpenAICompatible: Model {
    public let reach: Reach
    public let model: String
    private let url: URL
    private let apiKey: String?
    private let usesSchema: Bool
    private let transport: Transport

    /// - Parameters:
    ///   - url: The full address, ending in `/chat/completions`.
    ///   - reach: Where requests go. Left out, it is `.nowhere` for this machine and `.internet` for any other.
    ///   - usesSchema: Set to false for a service without `json_schema`. The form is then described in words.
    public init(url: URL, model: String, apiKey: String? = nil, reach: Reach? = nil, usesSchema: Bool = true, transport: Transport? = nil) {
        self.url = url
        self.model = model
        self.apiKey = apiKey
        self.reach = reach ?? (["localhost", "127.0.0.1", "::1"].contains(url.host ?? "") ? .nowhere : .internet)
        self.usesSchema = usesSchema
        self.transport = transport ?? HTTP.session
    }

    public func reply(to request: ModelRequest) async throws -> ModelReply {
        let headers = apiKey.map { ["Authorization": "Bearer \($0)"] } ?? [:]
        return try await read(HTTP.post(body(for: request), to: url, headers: headers, seconds: 600, transport), request)
    }

    func body(for request: ModelRequest) -> Value {
        let opening = Wording.opening(request)
        let schema = Wording.wrap(request.wants, as: "answer")
        var system = Wording.system
        if !usesSchema, !Wording.isPlain(request.wants) { system += "\n\nAnswer with JSON only, and nothing around it. It must match this JSON Schema:\n\(schema.json)" }
        var messages: [Value] = [["role": "system", "content": .string(system)]]
        if opening.images.isEmpty {
            messages.append(["role": "user", "content": .string(opening.text)])
        } else {
            let images: [Value] = opening.images.map { ["type": "image_url", "image_url": ["url": .string("data:\($0.imageType);base64,\($0.base64)")]] }
            messages.append(["role": "user", "content": .list([["type": "text", "text": .string(opening.text)]] + images)])
        }
        for turn in request.turns {
            messages.append(message(turn.reply, request.tools))
            messages += turn.results.map { ["role": "tool", "tool_call_id": .string($0.id), "content": .string($0.isError ? "Error: \($0.text)" : $0.text)] }
        }
        if let closing = Wording.closing(request) { messages.append(["role": "user", "content": .string(closing)]) }

        var fields: [String: Value] = ["model": .string(model), "messages": .list(messages)]
        if usesSchema, !Wording.isPlain(request.wants) {
            let name = request.wants.name.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
            fields["response_format"] = ["type": "json_schema", "json_schema": ["name": .string(name.isEmpty ? "answer" : name), "strict": true, "schema": schema]]
        }
        if !request.tools.isEmpty {
            fields["tools"] = .list(request.tools.map { tool in
                ["type": "function", "function": [
                    "name": .string(tool.name), "description": .string(tool.about), "parameters": Wording.wrap(tool.takes, as: "input"), "strict": true,
                ]]
            })
            if request.mustAnswer { fields["tool_choice"] = "none" }
        }
        return .record(fields)
    }

    private func message(_ reply: ModelReply, _ tools: [Contract]) -> Value {
        if let original = reply.original?["openai"] { return original }
        guard case .calls(let calls) = reply.content else { return ["role": "assistant", "content": .string(reply.answer?.text ?? "")] }
        return ["role": "assistant", "content": nil, "tool_calls": .list(calls.map { call in
            let input = Wording.wrapped(call.input, tools.first { $0.name == call.tool }?.takes, as: "input")
            return ["id": .string(call.id), "type": "function", "function": ["name": .string(call.tool), "arguments": .string(input.json)]]
        })]
    }

    func read(_ reply: Value, _ request: ModelRequest) throws -> ModelReply {
        guard case .list(let choices)? = reply["choices"], let choice = choices.first, let message = choice["message"] else {
            throw ModelError.unavailable("The service sent a reply that can't be read")
        }
        let reason = choice["finish_reason"]?.text
        if reason == "length" { throw ModelError.refused("The reply was cut short. Give the model less to work on") }
        if reason == "content_filter" { throw ModelError.refused("The service filtered the reply") }
        if case .string(let refusal)? = message["refusal"], !refusal.isEmpty { throw ModelError.refused(refusal) }

        var original: [String: Value] = ["role": "assistant", "content": message["content"] ?? .null]
        let content: ModelReply.Content
        if case .list(let calls)? = message["tool_calls"], !calls.isEmpty {
            original["tool_calls"] = .list(calls)
            content = .calls(calls.enumerated().map { index, call in
                let name = call["function"]?["name"]?.text ?? ""
                // Arguments arrive as a string of JSON. One that can't be read goes back as a wrong input.
                let input = (call["function"]?["arguments"]?.text).flatMap { try? JSONDecoder().decode(Value.self, from: Data($0.utf8)) } ?? .null
                let shape = request.tools.first { $0.name == name }?.takes
                return .init(id: call["id"]?.text ?? "\(index)", tool: name, input: shape.map { Wording.unwrap(input, $0, from: "input") } ?? input)
            })
        } else {
            var text = message["content"]?.text ?? ""
            if !usesSchema, let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end, !Wording.isPlain(request.wants) { text = String(text[start ... end]) }
            content = .answer(Wording.answer(text, request.wants))
        }
        func tokens(_ name: String) -> Int { if case .int(let count)? = reply["usage"]?[name] { count } else { 0 } }
        return ModelReply(
            content, model: reply["model"]?.text ?? model, original: ["openai": .record(original)],
            inputTokens: tokens("prompt_tokens"), outputTokens: tokens("completion_tokens"))
    }
}
