import Foundation

/// Steps that turn an input into an output, saved after each one.
///
/// Write one with `#Agent`, then give it to a `World` to check and run. An agent is a value: it
/// holds no model, no keys and no connections.
public struct Agent<Input: Generable, Output: Generable>: Sendable {
    public let blueprint: Blueprint
    /// The Swift between the braces.
    public let source: String
    public var name: String { blueprint.name }

    public init(name: String, about: String, input: String, file: String, source: String, steps: [Step]) {
        blueprint = Blueprint(name: name, about: about, input: input, file: file, takes: Input.shape, gives: Output.shape, steps: steps)
        self.source = source
    }

    /// Loads an agent that arrived as data, such as one a model wrote on the device.
    ///
    /// Every tool it uses must be in `tools` with the same contract, so it can't do anything the app
    /// didn't already allow.
    public init(_ blueprint: Blueprint, allowing tools: [any AnyTool]) throws {
        var problems: [Problem] = []
        if blueprint.takes != Input.shape || blueprint.gives != Output.shape {
            problems.append(Problem(line: 0, problem: "\(blueprint.name) takes \(blueprint.takes.name) and gives \(blueprint.gives.name)", fix: "Load it as Agent<\(blueprint.takes.name), \(blueprint.gives.name)>"))
        }
        let allowed = Dictionary(tools.map { ($0.contract.name, $0.contract) }) { first, _ in first }
        for (contract, line) in blueprint.steps.flatMap(\.tools) where allowed[contract.name] != contract {
            problems.append(Problem(line: line, problem: "\(blueprint.name) uses \(contract.name), which isn't allowed here", fix: "Add the tool to `allowing:`, or don't load this agent"))
        }
        if !problems.isEmpty { throw Problems(problems) }
        self.blueprint = blueprint
        source = ""
    }

    /// Use this agent as a step of another one.
    @discardableResult
    public func callAsFunction(_ input: Input) async throws -> Output { throw OnlyInAgent(name) }
}

extension Step {
    /// Every tool this step can call, with its line.
    var tools: [(Contract, Int)] {
        switch self {
        case .call(.tool(let contract), _, _, let line): [(contract, line)]
        case .call(.agent(let agent), _, _, _): agent.steps.flatMap(\.tools)
        case .pursue(_, _, let tools, _, _, _, _, let line): tools.map { ($0, line) }
        case .reply(_, _, _, let tools, _, _, _, let line): tools.map { ($0, line) }
        case .when(_, let then, let otherwise, _): (then + otherwise).flatMap(\.tools)
        case .choose(_, let cases, let otherwise, _): (cases.flatMap(\.steps) + (otherwise ?? [])).flatMap(\.tools)
        case .each(_, _, let steps, _), .collect(_, _, let steps, _, _), .improve(_, _, _, let steps, _, _): steps.flatMap(\.tools)
        case .attempt(let first, let second, _, _): (first + second).flatMap(\.tools)
        case .set, .ask, .pause, .require, .finish: []
        }
    }
}

/// An agent, with its types hidden, for lists of agents.
public protocol AnyAgent: Sendable {
    var blueprint: Blueprint { get }
    var source: String { get }
}

extension Agent: AnyAgent {}

/// Writes an agent as ordinary Swift.
///
/// ```swift
/// public let schoolLetter = #Agent("school_letter") { (photo: Photo) in
///     let letter = try await ask("Read this school letter.", about: photo, as: Letter.self)
///     for date in letter.dates {
///         try await addEvent(NewEvent(title: date.title, day: date.day))
///     }
///     return letter.dates.count
/// }
/// ```
///
/// The compiler checks the body, and then Swarm turns it into steps that are saved as they run.
/// It can use `let`, `if`, `guard`, `switch`, `for`, `return`, tools, other agents, ``ask(_:about:as:by:)``,
/// ``pursue(_:about:with:atMost:as:by:)``, ``reply(_:to:knowing:with:atMost:by:)``, ``improve(_:atMost:_:)``, ``attempt(_:otherwise:)`` and
/// ``require(_:_:)``. Anything else belongs in a ``Tool``.
@freestanding(expression)
public macro Agent<Input: Generable, Output: Generable>(
    _ name: String, _ about: String = "", _ body: (Input) async throws -> Output
) -> Agent<Input, Output> = #externalMacro(module: "SwarmMacros", type: "AgentMacro")

/// The same for an agent that gives nothing back.
///
/// `Ignored` is always `Void` in practice. Spelling out `Void` would make a body that ends in a `switch` whose
/// cases are all calls ambiguous, because then neither macro is the more specific one.
@freestanding(expression)
public macro Agent<Input: Generable, Ignored>(
    _ name: String, _ about: String = "", _ body: (Input) async throws -> Ignored
) -> Agent<Input, Nothing> = #externalMacro(module: "SwarmMacros", type: "AgentMacro")
