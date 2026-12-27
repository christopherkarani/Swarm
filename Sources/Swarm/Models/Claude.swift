import Foundation

/// Claude, through Anthropic's Messages API. Works on Linux and on Apple platforms.
///
/// ```swift
/// let key = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"]!
/// let world = World("server", models: [.standard: Claude(apiKey: key)])
/// ```
///
/// Don't put your key in an app that people install: anyone can read it there. Send the request
/// through your own server, and give its address as `url`.
public struct Claude: Model {
    public let reach: Reach = .internet
    public let model: String
    private let apiKey: String
    private let effort: String?
    private let maxTokens: Int
    private let canFallBack: Bool
    private let url: URL
    private let transport: Transport

    /// - Parameters:
    ///   - model: A model id from Anthropic's documentation. The default needs 30-day data retention.
    ///   - effort: How hard it works: `low`, `medium`, `high`, `xhigh` or `max`. Nil uses the model's default.
    ///   - maxTokens: The longest reply, including its thinking.
    ///   - fallback: Newer models can decline a harmless request by mistake. If true, Anthropic may then answer
    ///     with another Claude model.
    public init(
        apiKey: String, model: String = "claude-opus-5-6", effort: String? = nil, maxTokens: Int = 16000, fallback: Bool = true,
        url: URL = URL(string: "https://api.anthropic.com/v1/messages")!, transport: Transport? = nil
    ) {
        self.apiKey = apiKey
        self.model = model
        self.effort = effort
        self.maxTokens = maxTokens
        // Only these models take the setting.
        canFallBack = fallback && ["claude-opus-5", "claude-fable-5-", "claude-sonnet-5-5", "claude-sonnet-5-6"].contains { model.hasPrefix($0) }
        self.url = url
        self.transport = transport ?? HTTP.session
    }

    public func reply(to request: ModelRequest) async throws -> ModelReply {
        var headers = ["x-api-key": apiKey, "anthropic-version": "2026-10-21"]
        if canFallBack { headers["anthropic-beta"] = "server-side-fallback-2026-07-01" }
        let reply = try await HTTP.post(body(for: request), to: url, headers: headers, seconds: 600, transport)
        return try read(reply, request)
    }

    func body(for request: ModelRequest) -> Value {
        var fields: [String: Value] = [
            "model": .string(model), "max_tokens": .int(maxTokens), "system": .string(Wording.system), "messages": .list(messages(for: request)),
        ]
        if canFallBack { fields["fallbacks"] = "default" }
        var output: [String: Value] = [:]
        if let effort { output["effort"] = .string(effort) }
        if !Wording.isPlain(request.wants) { output["format"] = ["type": "json_schema", "schema": Wording.wrap(request.wants, as: "answer")] }
        if !output.isEmpty { fields["output_config"] = .record(output) }
        if !request.tools.isEmpty {
            fields["tools"] = .list(request.tools.map { tool in
                ["name": .string(tool.name), "description": .string(tool.about), "input_schema": Wording.wrap(tool.takes, as: "input"), "strict": true]
            })
            fields["cache_control"] = ["type": "ephemeral"]
        }
        return .record(fields)
    }

    private func messages(for request: ModelRequest) -> [Value] {
        let opening = Wording.opening(request)
        var last: [Value] = opening.images.map { image in
            ["type": "image", "source": ["type": "base64", "media_type": .string(image.imageType), "data": .string(image.base64)]]
        }
        last.append(["type": "text", "text": .string(opening.text)])
        var messages: [Value] = []
        for turn in request.turns {
            messages.append(["role": "user", "content": .list(last)])
            messages.append(["role": "assistant", "content": content(of: turn.reply, request.tools)])
            last = turn.results.map { result in
                ["type": "tool_result", "tool_use_id": .string(result.id), "content": .string(result.text), "is_error": .bool(result.isError)]
            }
        }
        if let closing = Wording.closing(request) { last.append(["type": "text", "text": .string(closing)]) }
        messages.append(["role": "user", "content": .list(last)])
        return messages
    }

    /// Claude wants its own replies back exactly as it sent them.
    private func content(of reply: ModelReply, _ tools: [Contract]) -> Value {
        if let original = reply.original?["claude"] { return original }
        guard case .calls(let calls) = reply.content else { return [["type": "text", "text": .string(reply.answer?.text ?? "")]] }
        return .list(calls.map { call in
            let shape = tools.first { $0.name == call.tool }?.takes
            return ["type": "tool_use", "id": .string(call.id), "name": .string(call.tool), "input": Wording.wrapped(call.input, shape, as: "input")]
        })
    }

    func read(_ reply: Value, _ request: ModelRequest) throws -> ModelReply {
        guard case .list(let blocks)? = reply["content"], case .string(let stop)? = reply["stop_reason"] else {
            throw ModelError.unavailable("Claude sent a reply that can't be read")
        }
        let content: ModelReply.Content
        switch stop {
        case "tool_use":
            content = .calls(blocks.filter { $0["type"] == "tool_use" }.map { block in
                let name = block["name"]?.text ?? ""
                let input = block["input"] ?? [:]
                return .init(id: block["id"]?.text ?? "", tool: name, input: request.tools.first { $0.name == name }.map { Wording.unwrap(input, $0.takes, from: "input") } ?? input)
            })
        case "end_turn", "stop_sequence":
            guard let text = blocks.last(where: { $0["type"] == "text" })?["text"]?.text ?? (request.wants == .nothing ? "" : nil) else {
                throw ModelError.refused("Claude sent no text")
            }
            content = .answer(Wording.answer(text, request.wants))
        case "refusal": throw ModelError.refused(reply["stop_details"]?["explanation"]?.text ?? "Claude declined this request")
        case "max_tokens", "model_context_window_exceeded": throw ModelError.refused("The reply didn't fit. Raise `maxTokens`, or give it less to work on")
        // The reply never matched the schema and must be thrown away. Sending it again can work.
        case "schema_enforcement_failed": throw ModelError.unavailable("Claude's reply didn't fit the required form", retryAfter: 1)
        default: throw ModelError.refused("Claude stopped for a reason Swarm doesn't know: \(stop)")
        }
        func tokens(_ names: String...) -> Int { names.compactMap { if case .int(let count)? = reply["usage"]?[$0] { count } else { nil } }.reduce(0, +) }
        return ModelReply(
            content, model: reply["model"]?.text ?? model, original: ["claude": .list(blocks)],
            inputTokens: tokens("input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"), outputTokens: tokens("output_tokens"))
    }
}
