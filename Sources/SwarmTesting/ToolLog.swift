import Swarm

/// Remembers every use of the tools you fake with `World.faking`.
public actor ToolLog {
    public struct Use: Sendable, Equatable, CustomStringConvertible {
        public let tool: String
        public let input: Value
        public var description: String { "\(tool) \(input.json)" }
    }

    public private(set) var uses: [Use] = []
    public init() {}

    func add(_ tool: String, _ input: Value) { uses.append(Use(tool: tool, input: input)) }

    /// What one tool was given, in order.
    public func inputs<Input, Output>(of tool: Tool<Input, Output>) -> [Input] {
        uses.filter { $0.tool == tool.contract.name }.compactMap { try? $0.input.decoded() }
    }
}

extension World {
    /// Supplies a tool that writes down its input and returns what you say.
    public func faking<Input, Output>(_ tool: Tool<Input, Output>, _ log: ToolLog, returning result: @escaping @Sendable (Input) throws -> Output) -> World {
        providing(tool) { input in
            await log.add(tool.contract.name, (try? Value(encoding: input)) ?? .null)
            return try result(input)
        }
    }

    public func faking<Input, Output>(_ tool: Tool<Input, Output>, _ log: ToolLog, returning result: Output) -> World {
        faking(tool, log) { _ in result }
    }

    public func faking<Input>(_ tool: Tool<Input, Nothing>, _ log: ToolLog) -> World {
        faking(tool, log) { _ in Nothing() }
    }

    /// Runs an agent to its end, giving the same answer to every question it asks.
    public func startAnswering<Input, Output>(_ answer: Answer, _ agent: Agent<Input, Output>, _ input: Input, for person: Person = .owner) async throws -> Run<Output> {
        var run = try await start(agent, input, for: person)
        for _ in 0 ..< 100 {
            guard run.status == .waiting else { break }
            run = answer == .yes ? try await approve(run, by: person) : try await decline(run, by: person)
        }
        return run
    }
}
