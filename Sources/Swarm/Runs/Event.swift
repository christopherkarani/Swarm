import Foundation

/// Who a run belongs to. On a server every run has one, and only that person can answer its questions
/// unless the `World` says otherwise.
public struct Person: Codable, Sendable, Hashable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let id: String
    public init(_ id: String) { self.id = id }
    public init(stringLiteral value: String) { id = value }
    public var description: String { id }
    /// The person holding the device. For apps with one user.
    public static let owner: Person = "owner"
    /// In `World.asking(_:of:)`: the person the run is for.
    public static let whoeverAsks: Person = "*"

    public init(from decoder: any Decoder) throws { id = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(id)
    }
}

/// One exact use of a tool.
public struct Call: Codable, Sendable, Hashable {
    /// Where in the agent, including which pass of a loop, such as `1[2].0`.
    public let step: String
    public let line: Int
    public let tool: String
    public let about: String
    public let input: Value
    public let does: Effect
    public let sends: Reach
    /// True if approving this sends out information that otherwise has to stay here.
    public let leaves: Bool
    public let madeFrom: [Int]
    /// Stands for this tool with this input at this step. Any difference gives another one.
    public let fingerprint: Fingerprint
    public let memory: MemoryUse?
    /// Where what is remembered may go.
    public let limit: Reach?
    /// Whether this was made from something others wrote.
    public let outside: Bool?
    /// The input's fields in the order they were written.
    let order: [String]?

    init(step: String, line: Int, contract: Contract, input: Value, leaves: Bool, madeFrom: [Int], limit: Reach = .anywhere, outside: Bool = false) {
        self.step = step
        self.line = line
        tool = contract.name
        about = contract.about
        self.input = input
        does = contract.does
        sends = contract.sends
        self.leaves = leaves
        self.madeFrom = madeFrom
        memory = contract.memory
        self.limit = contract.memory?.kind == .remember ? limit : nil
        self.outside = outside ? true : nil
        order = if case .record(_, _, let fields) = contract.takes, fields.count > 1 { fields.map(\.name) } else { nil }
        fingerprint = Fingerprint(of: [Value.string(step), .string(contract.name), input])
    }
}

/// Something only a person can settle. It is saved with the run, so it can be answered days later,
/// from another device, and it draws only on typed data that no model wrote.
public struct Question: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        /// May these changes be made?
        case approve
        /// A change was cut off part way. Did it happen?
        case didItHappen
    }

    public let id: String
    public let kind: Kind
    public let person: Person
    public let agent: String
    /// Everything a yes covers, in order. Nothing else is covered.
    public let changes: [Call]
    /// False if later changes depend on something that isn't known yet, so more questions may follow.
    public let isComplete: Bool

    /// The id of the run this belongs to.
    public var run: String { String(id.prefix { $0 != "." }) }
}

public enum Answer: String, Codable, Sendable {
    /// Make the changes. For `didItHappen`: it did.
    case yes
    /// Don't make them. For `didItHappen`: it didn't, so make the change now.
    case no
}

/// Why a step or a run failed.
public struct Failure: Error, Codable, Sendable, Hashable, CustomStringConvertible {
    public let line: Int
    public let problem: String
    public let fix: String
    private let no: Bool?
    /// Whether a person said no to a change, so that this isn't a mistake.
    public var saidNo: Bool { no == true }

    public init(line: Int = 0, problem: String, fix: String = "") { self.init(line: line, problem: problem, fix: fix, no: nil) }

    init(line: Int, problem: String, fix: String = "", no: Bool?) {
        self.line = line
        self.problem = problem
        self.fix = fix
        self.no = no
    }

    public var description: String { (line > 0 ? "line \(line): " : "") + problem + (fix.isEmpty ? "" : ". \(fix)") }
}

/// Something that happened in a run. Events are only ever added.
public struct Event: Codable, Sendable, Hashable, Identifiable {
    public let id: Int
    public let step: String
    public let line: Int
    public let at: Date
    /// The events whose values this one was made from.
    public let madeFrom: [Int]
    public let fact: Fact
    /// Where the result may go, for facts that were recalled.
    public var limit: Reach?

    public enum Fact: Codable, Sendable, Hashable {
        case started(input: Value)
        case replied(ModelReply, request: Fingerprint)
        /// The request had this many tokens too many. A smaller one follows.
        case tooLong(by: Int, request: Fingerprint)
        /// Saved before a change is made, so a crash can't hide it.
        case began(Call)
        case returned(Value, call: Call, change: Bool)
        case failed(String, call: Fingerprint)
        /// A change that was cut off turned out not to have been made.
        case didNotHappen(call: Fingerprint)
        case waiting(Question)
        case answered(Answer, question: String, by: Person)
        /// Paused with everything saved. `resume` carries on.
        case stopped(String, retryAt: Date?)
        /// The agent waits for a time.
        case sleeping(until: Date)
        case woke
        case retried
        case finished(Value)
        case ended(Failure)
    }
}

/// A run as it is stored, on any host.
public struct SavedRun: Codable, Sendable, Hashable, Identifiable {
    /// The version of this format.
    public var format = 1
    public let id: String
    public let person: Person
    /// The steps this run started with. A newer version of the agent never changes a run that is under way.
    public let agent: Blueprint
    public let startedAt: Date
    /// The chat this run answers in, if it does.
    public let chat: Turn?
    public internal(set) var events: [Event]

    public enum Status: String, Codable, Sendable { case working, waiting, stopped, done, failed }

    public init(id: String, person: Person, agent: Blueprint, input: Value, startedAt: Date, chat: Turn? = nil) {
        self.id = id
        self.person = person
        self.agent = agent
        self.startedAt = startedAt
        self.chat = chat
        events = [Event(id: 0, step: "", line: 0, at: startedAt, madeFrom: [], fact: .started(input: input))]
    }

    public init(_ run: SavedRun, adding events: [Event]) {
        self = run
        self.events += events
    }

    public var status: Status {
        switch events.last?.fact {
        case .waiting: .waiting
        case .stopped, .sleeping: .stopped
        case .finished: .done
        case .ended: .failed
        default: .working
        }
    }

    public var question: Question? {
        if case .waiting(let question)? = events.last?.fact { question } else { nil }
    }

    public var input: Value {
        if case .started(let input)? = events.first?.fact { input } else { .null }
    }

    /// When a worker should pick this up: now, later, or never without a person.
    public var wakeAt: Date? {
        switch events.last?.fact {
        case .waiting, .finished, .ended: nil
        case .stopped(_, let retryAt): retryAt ?? events.last?.at
        case .sleeping(let until): until
        default: events.last?.at
        }
    }
}

extension SavedRun {
    package static func copy(_ run: SavedRun, events: [Event]) -> SavedRun {
        var copy = run
        copy.events = events
        return copy
    }
}

/// A run with its output type.
public struct Run<Output: Generable>: Sendable, Identifiable {
    public let saved: SavedRun
    public init(_ saved: SavedRun) { self.saved = saved }

    public var id: String { saved.id }
    public var status: SavedRun.Status { saved.status }
    public var question: Question? { saved.question }
    public var events: [Event] { saved.events }

    /// What the agent returned, once it is done. An agent that may return nil then gives `.some(nil)`, so look at ``status`` there.
    public var output: Output? {
        guard case .finished(let value)? = saved.events.last?.fact else { return nil }
        // Without the type it would be read as an `Output?`, and a returned nil would look like no output.
        return try? value.decoded(as: Output.self)
    }

    public var failure: Failure? {
        if case .ended(let failure)? = saved.events.last?.fact { failure } else { nil }
    }

    /// Every change this run made, in order.
    public var changes: [Call] {
        events.compactMap { if case .returned(_, let call, true) = $0.fact { call } else { nil } }
    }
}
