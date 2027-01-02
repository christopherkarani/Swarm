import Foundation

/// The kind of model a step needs. Each `World` says which model that is.
public enum Role: String, Codable, Sendable, Hashable, CodingKeyRepresentable {
    /// Quick and cheap: sorting, short rewrites.
    case small
    case standard
    /// The best available, for hard judgement.
    case careful
}

/// A value an agent works out without a model or a tool.
public indirect enum Expr: Codable, Sendable, Hashable {
    case literal(Value)
    case local(String)
    case field(Expr, String)
    case item(Expr, Expr)
    case list([Expr])
    case range(Expr, Expr, closed: Bool)
    case new(Shape, [NewField])
    case join([Expr])
    case not(Expr)
    case both(Expr, Expr)
    case equal(Expr, Expr)
    case less(Expr, Expr)
    case either(Expr, Expr)
    case pick(Expr, Expr, Expr)
    case math(Operator, Expr, Expr)

    public enum Operator: String, Codable, Sendable { case plus, minus, times }
    public struct NewField: Codable, Sendable, Hashable {
        public let name: String
        public let value: Expr
    }

    public static func record(_ shape: Shape, _ fields: [(String, Expr)]) -> Expr {
        .new(shape, fields.map { NewField(name: $0.0, value: $0.1) })
    }
}

extension Value: Hashable {
    public func hash(into hasher: inout Hasher) { hasher.combine(json) }
}

/// What to do with material that is too long for the model.
public enum Long: String, Codable, Sendable, Hashable {
    /// Read it in parts, and put together what each one says. A list is collected from all parts. Anything else is
    /// answered from notes on them, so small details can get lost.
    case inPieces
}

/// One thing an agent does. `#Agent` writes these, and nothing else can run.
public indirect enum Step: Codable, Sendable, Hashable {
    case set(String, Expr)
    case call(Callee, Expr, save: String?, line: Int)
    case ask(Expr, about: Expr?, as: Shape, by: Role, long: Long?, save: String?, line: Int)
    case pursue(Expr, about: Expr?, with: [Contract], atMost: Int, as: Shape, by: Role, save: String?, line: Int)
    case reply(Expr, to: Expr, knowing: Expr?, with: [Contract], atMost: Int, by: Role, save: String?, line: Int)
    /// Waits for a time, or for a number of seconds.
    case pause(until: Expr?, seconds: Expr?, line: Int)
    case when([Condition], then: [Step], else: [Step], line: Int)
    case choose(Expr, [Case], otherwise: [Step]?, line: Int)
    case each(String, in: Expr, do: [Step], line: Int)
    case collect(Expr, as: String, do: [Step], save: String?, line: Int)
    case improve(Expr, atMost: Int, as: String, do: [Step], save: String?, line: Int)
    case attempt([Step], otherwise: [Step], save: String?, line: Int)
    case require(Expr, why: Expr, line: Int)
    case finish(Expr)

    public enum Condition: Codable, Sendable, Hashable {
        case test(Expr)
        case bind(String, Expr)
    }

    public struct Case: Codable, Sendable, Hashable {
        public let values: [Expr]
        public let steps: [Step]
        public init(_ values: [Expr], do steps: [Step]) {
            self.values = values
            self.steps = steps
        }
    }
}

public indirect enum Callee: Codable, Sendable, Hashable {
    case tool(Contract)
    case agent(Blueprint)
}

/// An agent as data, without its Swift types.
public struct Blueprint: Codable, Sendable, Hashable {
    public let name: String
    public let about: String
    /// The name its body gives the input.
    public let input: String
    public let file: String
    public let takes: Shape
    public let gives: Shape
    public let steps: [Step]

    /// Changes when a step changes, and not when a line number or comment does.
    public var fingerprint: Fingerprint {
        Fingerprint(of: Blueprint(name: name, about: "", input: input, file: "", takes: takes, gives: gives, steps: steps.map(\.withoutLines)))
    }
}

extension Blueprint {
    /// The same steps, with this model for every `ask`. Only for lists of plain steps.
    func asking(_ role: Role) -> Blueprint {
        func change(_ step: Step) -> Step {
            switch step {
            case .ask(let prompt, let about, let shape, _, let long, let save, let line): .ask(prompt, about: about, as: shape, by: role, long: long, save: save, line: line)
            case .when(let tests, let then, let otherwise, let line): .when(tests, then: then.map(change), else: otherwise.map(change), line: line)
            default: step
            }
        }
        return Blueprint(name: name, about: about, input: input, file: file, takes: takes, gives: gives, steps: steps.map(change))
    }
}

extension Step {
    /// The step with every line number set to 0.
    var withoutLines: Step {
        func bare(_ steps: [Step]) -> [Step] { steps.map(\.withoutLines) }
        switch self {
        case .set, .finish: return self
        case .call(.agent(let agent), let input, let save, _):
            let inner = Blueprint(name: agent.name, about: "", input: agent.input, file: "", takes: agent.takes, gives: agent.gives, steps: bare(agent.steps))
            return .call(.agent(inner), input, save: save, line: 0)
        case .call(let callee, let input, let save, _): return .call(callee, input, save: save, line: 0)
        case .ask(let prompt, let about, let shape, let role, let long, let save, _):
            return .ask(prompt, about: about, as: shape, by: role, long: long, save: save, line: 0)
        case .pursue(let goal, let about, let tools, let limit, let shape, let role, let save, _):
            return .pursue(goal, about: about, with: tools, atMost: limit, as: shape, by: role, save: save, line: 0)
        case .reply(let text, let message, let knowing, let tools, let limit, let role, let save, _):
            return .reply(text, to: message, knowing: knowing, with: tools, atMost: limit, by: role, save: save, line: 0)
        case .pause(let until, let seconds, _): return .pause(until: until, seconds: seconds, line: 0)
        case .when(let tests, let then, let otherwise, _): return .when(tests, then: bare(then), else: bare(otherwise), line: 0)
        case .choose(let subject, let cases, let otherwise, _):
            return .choose(subject, cases.map { Case($0.values, do: bare($0.steps)) }, otherwise: otherwise.map(bare), line: 0)
        case .each(let name, let items, let steps, _): return .each(name, in: items, do: bare(steps), line: 0)
        case .collect(let items, let name, let steps, let save, _): return .collect(items, as: name, do: bare(steps), save: save, line: 0)
        case .improve(let start, let limit, let name, let steps, let save, _):
            return .improve(start, atMost: limit, as: name, do: bare(steps), save: save, line: 0)
        case .attempt(let first, let second, let save, _): return .attempt(bare(first), otherwise: bare(second), save: save, line: 0)
        case .require(let test, let why, _): return .require(test, why: why, line: 0)
        }
    }
}
