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
    private let stream: StreamTransport
    public let price: Price?

    /// - Parameters:
    ///   - model: A model id from Anthropic's documentation. The default needs 30-day data retention.
    ///   - effort: How hard it works: `low`, `medium`, `high`, `xhigh` or `max`. Nil uses the model's default.
    ///   - maxTokens: The longest reply, including its thinking.
    ///   - fallback: Newer models can decline a harmless request by mistake. If true, Anthropic may then answer
    ///     with another Claude model.
    ///   - price: For `World.limiting`. Swarm knows the prices of current models. Cached input counts at the full price.
    public init(
        apiKey: String, model: String = "claude-opus-5-6", effort: String? = nil, maxTokens: Int = 16000, fallback: Bool = true,
        url: URL = URL(string: "https://api.anthropic.com/v1/messages")!, transport: Transport? = nil, stream: StreamTransport? = nil, price: Price? = nil
    ) {
        self.apiKey = apiKey
        self.model = model
        self.effort = effort
        self.maxTokens = maxTokens
        // Only these models take the setting.
        canFallBack = fallback && ["claude-opus-5", "claude-fable-5-", "claude-sonnet-5-5", "claude-sonnet-5-6"].contains { model.hasPrefix($0) }
        self.url = url
        self.transport = transport ?? HTTP.session
        self.stream = stream ?? HTTP.streaming
        self.price = price ?? Self.prices.first { model.hasPrefix($0.0) }?.1
    }

    /// From Anthropic's price list of December 2026, the longer names first.
    private static let prices: [(String, Price)] = [
        ("claude-opus-5-6", Price(input: 4, output: 20)), ("claude-opus-5-5", Price(input: 4, output: 20)), ("claude-opus-", Price(input: 5, output: 25)),
        ("claude-sonnet-5", Price(input: 2, output: 10)), ("claude-sonnet-4-6", Price(input: 3, output: 15)),
        // Long prompts cost this. Short ones cost a fifth.
        ("claude-haiku-5-5", Price(input: 0.5, output: 2.5)), ("claude-haiku-4-5", Price(input: 1, output: 5)),
        ("claude-fable-5-2", Price(input: 8, output: 40)), ("claude-fable-5", Price(input: 10, output: 50)),
    ]

    public func reply(to request: ModelRequest) async throws -> ModelReply {
        let reply = try await HTTP.post(body(for: request), to: url, headers: headers, seconds: 600, transport)
        return try read(reply, request)
    }

    private var headers: [String: String] {
        var headers = ["x-api-key": apiKey, "anthropic-version": "2026-10-21"]
        if canFallBack { headers["anthropic-beta"] = "server-side-fallback-2026-07-01" }
        return headers
    }

    public func reply(to request: ModelRequest, writing: @escaping @Sendable (String) -> Void) async throws -> ModelReply {
        guard case .record(var fields) = body(for: request) else { return try await reply(to: request) }
        fields["stream"] = true
        var message = Streamed()
        for try await data in try await HTTP.events(.record(fields), to: url, headers: headers, seconds: 600, stream) {
            let before = message.text
            try message.take(data)
            if message.text != before { writing(message.text) }
        }
        guard message.isComplete else { throw ModelError.unavailable("Claude's reply broke off") }
        return try read(message.whole, request)
    }

    /// Puts a streamed reply together again, as it would have come in one piece.
    struct Streamed {
        private var message: [String: Value] = [:]
        private var blocks: [[String: Value]] = []
        private var inputs: [Int: String] = [:]
        private(set) var isComplete = false

        var whole: Value { .record(message.merging(["content": .list(blocks.map(Value.record))]) { $1 }) }
        /// What a person should see: everything said, also when another model went on in the middle.
        var text: String { blocks.filter { $0["type"] == "text" }.map { $0["text"]?.text ?? "" }.joined() }

        mutating func take(_ event: Value) throws {
            func record(_ value: Value?) -> [String: Value] { if case .record(let fields)? = value { fields } else { [:] } }
            guard case .int(let index) = event["index"] ?? .int(0) else { return }
            switch event["type"]?.text {
            case "message_start": message = record(event["message"])
            case "content_block_start":
                while blocks.count <= index { blocks.append([:]) }
                blocks[index] = record(event["content_block"])
            case "content_block_delta":
                guard blocks.indices.contains(index), let delta = event["delta"] else { return }
                func grow(_ field: String) { blocks[index][field] = .string((blocks[index][field]?.text ?? "") + (delta[field]?.text ?? "")) }
                switch delta["type"]?.text {
                case "text_delta": grow("text")
                case "thinking_delta": grow("thinking")
                case "signature_delta": blocks[index]["signature"] = delta["signature"]
                case "input_json_delta": inputs[index, default: ""] += delta["partial_json"]?.text ?? ""
                default: break
                }
            case "content_block_stop":
                guard let json = inputs[index], !json.isEmpty else { return }
                // One that can't be read goes back to the model as a wrong input.
                blocks[index]["input"] = (try? JSONDecoder().decode(Value.self, from: Data(json.utf8))) ?? .string(json)
            case "message_delta":
                message.merge(record(event["delta"])) { $1 }
                message["usage"] = .record(record(message["usage"]).merging(record(event["usage"])) { $1 })
            case "message_stop": isComplete = true
            case "error":
                let why = event["error"]?["message"]?.text ?? "Claude sent an error"
                if event["error"]?["type"] == "invalid_request_error" { throw ModelError.refused(why) }
                throw ModelError.unavailable(why)
            default: break
            }
        }
    }

    func body(for request: ModelRequest) -> Value {
        var fields: [String: Value] = [
            "model": .string(model), "max_tokens": .int(maxTokens), "system": .string(Wording.instructions(request)), "messages": .list(messages(for: request)),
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
        }
        if !request.tools.isEmpty || request.conversation != nil { fields["cache_control"] = ["type": "ephemeral"] }
        return .record(fields)
    }

    private func messages(for request: ModelRequest) -> [Value] {
        let opening = Wording.opening(request)
        var last: [Value] = opening.images.map { image in
            ["type": "image", "source": ["type": "base64", "media_type": .string(image.imageType), "data": .string(image.base64)]]
        }
        last.append(["type": "text", "text": .string(opening.text)])
        var messages: [Value] = Wording.past(request).map { ["role": .string($0.who == .agent ? "assistant" : "user"), "content": .string($0.text)] }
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
        if case .list(let blocks)? = reply.original?["claude"] { return .list(Self.echo(blocks)) }
        guard case .calls(let calls) = reply.content else { return [["type": "text", "text": .string(reply.answer?.text ?? "")]] }
        return .list(calls.map { call in
            let shape = tools.first { $0.name == call.tool }?.takes
            return ["type": "tool_use", "id": .string(call.id), "name": .string(call.tool), "input": Wording.wrapped(call.input, shape, as: "input")]
        })
    }

    /// When another model went on in the middle of a reply, only the text before that point may be sent back.
    private static func echo(_ blocks: [Value]) -> [Value] {
        guard let change = blocks.lastIndex(where: { $0["type"] == "fallback" }) else { return blocks }
        return blocks[..<change].filter { $0["type"] == "text" || $0["type"] == "fallback" } + blocks[change...]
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
            let texts = blocks.filter { $0["type"] == "text" }.compactMap { $0["text"]?.text }
            // A reply that another model finished is in two parts.
            let isSplit = blocks.contains { $0["type"] == "fallback" }
            guard let text = (isSplit && !texts.isEmpty ? texts.joined() : texts.last) ?? (request.wants == .nothing ? "" : nil) else {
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
