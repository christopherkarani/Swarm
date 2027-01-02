import Swarm

/// A model that says what you tell it to, so agents can be tested without a real one.
///
/// ```swift
/// let model = Scripted([.answer(Letter(dates: [], summary: "No dates")), .answer("Thanks")])
/// ```
public struct Scripted: Model {
    public enum Reply: Sendable {
        case value(Value)
        case use([(tool: String, input: Value)])
        case fail(ModelError)

        public static func answer(_ value: some Generable) -> Reply { .value((try? Value(encoding: value)) ?? .null) }
        /// Uses one tool. Only `pursue` allows this.
        public static func call<Input: Generable, Output>(_ tool: Tool<Input, Output>, _ input: Input) -> Reply {
            .use([(tool.contract.name, (try? Value(encoding: input)) ?? .null)])
        }
    }

    private actor Script {
        var replies: [Reply]
        var requests: [ModelRequest] = []
        init(_ replies: [Reply]) { self.replies = replies }
        func next(_ request: ModelRequest) throws -> Reply {
            requests.append(request)
            guard !replies.isEmpty else { throw ModelError.refused("The script has no reply left for: \(request.prompt)") }
            return replies.removeFirst()
        }

        func note(_ request: ModelRequest) { requests.append(request) }
    }

    public let reach: Reach
    /// How many tokens it takes. Longer requests are made shorter, as for a real model.
    public let holds: Int?
    /// What it costs, to test `World.limiting`. Each reply then counts as a million tokens read and none written.
    public let price: Price?
    private let script: Script
    private let decide: (@Sendable (ModelRequest) async throws -> Reply)?

    /// Gives these replies in order. It stands for a cloud model. For one on the device, add `reach: .nowhere`. Steps that run together may ask in any order: decide by the
    /// request instead when that matters.
    public init(_ replies: [Reply], reach: Reach = .internet, holds: Int? = nil, dollarsPerReply dollars: Double? = nil) {
        self.reach = reach
        price = dollars.map { Price(input: $0, output: 0) } ?? (reach == .nowhere ? Price(input: 0, output: 0) : nil)
        self.holds = holds
        script = Script(replies)
        decide = nil
    }

    /// Decides each reply from the request.
    public init(reach: Reach = .internet, holds: Int? = nil, dollarsPerReply dollars: Double? = nil, _ decide: @escaping @Sendable (ModelRequest) async throws -> Reply) {
        self.reach = reach
        price = dollars.map { Price(input: $0, output: 0) } ?? (reach == .nowhere ? Price(input: 0, output: 0) : nil)
        self.holds = holds
        script = Script([])
        self.decide = decide
    }

    /// Everything the model was asked.
    public var requests: [ModelRequest] { get async { await script.requests } }

    /// A script for `World.learning` gives facts alone, and they are all about the person.
    private static func lasting(_ value: Value, _ wants: Shape) -> Value {
        guard case .list(.record(_, _, let fields)) = wants, fields.last?.name == Learn.kind, case .list(let items) = value else { return value }
        return .list(items.map { item in
            guard case .record(var found) = item, found[Learn.kind] == nil else { return item }
            found[Learn.kind] = "about_person"
            return .record(found)
        })
    }

    public func reply(to request: ModelRequest) async throws -> ModelReply {
        let reply: Reply
        if let decide {
            await script.note(request)
            reply = try await decide(request)
        } else {
            reply = try await script.next(request)
        }
        switch reply {
        case .value(let value): return ModelReply(.answer(Self.lasting(value, request.wants)), model: "scripted", inputTokens: 1_000_000)
        case .use(let calls):
            let all = calls.enumerated().map { ModelReply.ToolCall(id: "\(request.turns.count).\($0.offset)", tool: $0.element.tool, input: $0.element.input) }
            return ModelReply(.calls(all), model: "scripted", inputTokens: 1_000_000)
        case .fail(let error): throw error
        }
    }
}
