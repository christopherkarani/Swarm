import Foundation

/// What a tool's code knows about the run it works for.
public struct Context: Sendable, Hashable {
    public let person: Person
    public let run: String
    /// The same for every try of one change, and different for any other. Pass it to services that
    /// accept an idempotency key.
    public let key: String
}

/// Throw this from a change when you can't tell whether it was made, such as after a timeout.
/// Swarm then finds out or asks, and never just tries again.
public struct OutcomeUnknown: Error, Sendable {
    public init() {}
}

/// Everything outside the agent: the models, the code behind each tool, the rules and the storage.
///
/// ```swift
/// let server = World("server", models: [.standard: Claude(apiKey: key)], store: store)
///     .providing(findClash) { day in try await calendar.clash(on: day) }
///     .providing(addEvent) { event in try await calendar.add(event); return Nothing() }
/// ```
public struct World: Sendable {
    struct Provided: Sendable {
        let contract: Contract
        let run: @Sendable (Value, Context) async throws -> Value
        /// The result if the change was made, and nil if it wasn't.
        let settle: (@Sendable (Value, Context) async throws -> Value?)?
    }

    public let name: String
    public let store: any RunStore
    let models: [Role: any Model]
    var provided: [String: Provided] = [:]
    var required: [String: @Sendable (Value, Context) async throws -> Void] = [:]
    public private(set) var rules = Rules()
    var mayAnswer: @Sendable (Person, Question) -> Bool = { $0 == $1.person }
    var stopSignal = StopSignal()
    /// How long a crashed process keeps others from taking its run over.
    var leaseSeconds = 30.0
    var atOnce = 8
    var watching: (@Sendable (SavedRun, [Event]) -> Void)?
    var telling: (@Sendable (News) async throws -> Void)?
    var previewing: (@Sendable (SavedRun, String) -> Void)?
    package var limits = Limits()
    let cuts = Cuts()
    var learns: [MemoryDefinition] = []
    package var now: @Sendable () -> Date = { Date() }

    /// - Parameters:
    ///   - models: One for each role the agents use. A role can share a model with another.
    ///   - mayReach: Where the input and tool results may go. Leave it out to mean "wherever these models are".
    ///   - store: Where runs are kept. In memory unless you say otherwise.
    public init(_ name: String, models: [Role: any Model], mayReach: Reach? = nil, store: any RunStore = MemoryStore()) {
        self.name = name
        self.models = models
        self.store = store
        rules.models = models.mapValues(\.reach)
        rules.holds = models.compactMapValues(\.holds)
        rules.mayReach = mayReach ?? models.values.reduce(into: Reach.nowhere) { $0.formUnion($1.reach) }
    }

    /// Supplies the code behind a tool.
    ///
    /// For a change, throw only if it was certainly not made. If you can't tell, throw ``OutcomeUnknown``.
    ///
    /// - Parameter happened: For a change: looks up whether it was already made. Return its result if so,
    ///   and nil if not. Without this, a change cut off by a crash becomes a question for a person.
    public func providing<Input, Output>(
        _ tool: Tool<Input, Output>, happened: (@Sendable (Input) async throws -> Output?)? = nil,
        _ body: @escaping @Sendable (Input) async throws -> Output
    ) -> World {
        var look: (@Sendable (Input, Context) async throws -> Output?)?
        if let happened { look = { @Sendable input, _ in try await happened(input) } }
        return providing(tool, happened: look, { @Sendable (input: Input, _: Context) in try await body(input) })
    }

    /// Supplies the code behind a tool that takes nothing.
    public func providing<Output>(_ tool: Tool<Nothing, Output>, _ body: @escaping @Sendable () async throws -> Output) -> World {
        providing(tool) { @Sendable (_: Nothing) in try await body() }
    }

    /// Supplies the code behind a tool that needs to know the person or the run.
    public func providing<Input, Output>(
        _ tool: Tool<Input, Output>, happened: (@Sendable (Input, Context) async throws -> Output?)? = nil,
        _ body: @escaping @Sendable (Input, Context) async throws -> Output
    ) -> World {
        var copy = self
        var settle: (@Sendable (Value, Context) async throws -> Value?)?
        if let happened {
            settle = { @Sendable input, context in
                guard let result = try await happened(input.decoded(), context) else { return nil }
                return try Value(encoding: result)
            }
        }
        let run: @Sendable (Value, Context) async throws -> Value = { input, context in
            let result = try await body(input.decoded(as: Input.self), context)
            return try Value(encoding: result)
        }
        copy.provided[tool.contract.name] = Provided(contract: tool.contract, run: run, settle: settle)
        if happened != nil { copy.rules.canSettle.insert(tool.contract.name) } else { copy.rules.canSettle.remove(tool.contract.name) }
        return copy
    }

    /// Looks at a change before anyone is asked about it, and again right before it is made. Throw when it can't be right, such
    /// as a refund of more than the order cost: then nobody is asked, and the model reads why.
    ///
    /// ```swift
    /// .requiring(refund) { refund, _ in
    ///     guard let order = try await orders.find(refund.order), refund.cents <= order.cents else { throw Failure(problem: "That is more than the order cost") }
    /// }
    /// ```
    public func requiring<Input, Output>(_ tool: Tool<Input, Output>, _ check: @escaping @Sendable (Input, Context) async throws -> Void) -> World {
        var copy = self
        copy.required[tool.contract.name] = { input, context in try await check(input.decoded(as: Input.self), context) }
        return copy
    }

    /// Lets these tools make changes without asking.
    public func allowing(_ tools: any AnyTool...) -> World {
        var copy = self
        copy.rules.allowed.formUnion(tools.map(\.contract.name))
        return copy
    }

    /// Asks before these tools run, even though they only read.
    public func askingFirst(_ tools: any AnyTool...) -> World {
        var copy = self
        copy.rules.askFirst.formUnion(tools.map(\.contract.name))
        return copy
    }

    /// Decides who may answer a question. Without this, only the person the run belongs to.
    public func answered(by allowed: @escaping @Sendable (Person, Question) -> Bool) -> World {
        var copy = self
        copy.mayAnswer = allowed
        return copy
    }

    /// Asks someone else about these tools, such as the owner of a shop about a customer's refund. ``Person/whoeverAsks``
    /// means the person a run is for, which is what happens without this.
    public func asking(_ tools: any AnyTool..., of person: Person) -> World {
        var copy = self
        for tool in tools { copy.rules.asks[tool.contract.name] = person }
        return copy
    }

    /// Asks this person about every change that isn't named in `asking`. A forgotten fact is still the person's own matter.
    package func askingUnlessSaid(_ person: Person) -> World {
        var copy = self
        copy.rules.asksUnlessSaid = person
        return copy
    }

    /// Stops runaway cost. Both limits count across every process that shares the store.
    ///
    /// - Parameters:
    ///   - messagesPerDay: How many messages one person may send in chats in a day.
    ///   - dollarsPerMonth: What all model replies together may cost in a month. Runs then pause until the next one.
    public func limiting(messagesPerDay: Int? = nil, dollarsPerMonth: Double? = nil) -> World {
        var copy = self
        copy.limits = Limits(messagesPerDay: messagesPerDay, dollarsPerMonth: dollarsPerMonth)
        return copy
    }

    /// Called with the text of a chat reply while it is being written. Nothing of it is saved yet, and an empty text
    /// means that it starts again.
    public func previewing(_ body: @escaping @Sendable (SavedRun, String) -> Void) -> World {
        var copy = self
        copy.previewing = body
        return copy
    }

    /// Pauses every run of this world when the signal is given.
    public func stopping(on signal: StopSignal) -> World {
        var copy = self
        copy.stopSignal = signal
        return copy
    }

    /// Called after events are saved. For progress on a screen, logs and traces.
    public func watching(_ body: @escaping @Sendable (SavedRun, [Event]) -> Void) -> World {
        var copy = self
        copy.watching = body
        return copy
    }

    /// Called when a run needs its person, is done, has failed or is stuck, such as to write them an email. Chats tell
    /// people themselves, so their runs aren't reported here. A question may also be whether a change that was cut off
    /// did happen: its ``Question/kind`` says so.
    ///
    /// It is called before the news is saved, so nobody misses it: if it throws or the process dies, it is called again
    /// with the same ``News/id``. Until it returns, the run is held, and `answer` waits up to ten seconds for that.
    public func telling(_ body: @escaping @Sendable (News) async throws -> Void) -> World {
        var copy = self
        copy.telling = body
        return copy
    }

    // MARK: Running

    /// Checks the agent, then runs it until it is done or needs a person.
    ///
    /// - Parameter person: Who this is for. An app with one user can leave it out.
    @discardableResult
    public func start<Input, Output>(_ agent: Agent<Input, Output>, _ input: Input, for person: Person = .owner) async throws -> Run<Output> {
        try await Run(drive(create(agent, input, for: person)))
    }

    @discardableResult
    public func start<Output>(_ agent: Agent<Nothing, Output>, for person: Person = .owner) async throws -> Run<Output> {
        try await start(agent, Nothing(), for: person)
    }

    /// Checks the agent and saves a new run without starting it, for a worker to pick up.
    ///
    /// - Parameter id: Give your own, such as the id of the request, so that a request sent twice makes one run.
    @discardableResult
    public func create<Input, Output>(_ agent: Agent<Input, Output>, _ input: Input, for person: Person, id: String? = nil) async throws -> String {
        try await create(agent.blueprint, Value(encoding: input), for: person, id: id)
    }

    package func create(_ agent: Blueprint, _ input: Value, for person: Person, id: String? = nil) async throws -> String {
        let problems = check(agent)
        if !problems.isEmpty { throw Problems(problems) }
        if let problem = agent.takes.mismatch(input) { throw Failure(problem: "Wrong input for \(agent.name): \(problem)", fix: "Give a \(agent.takes.name)") }
        let run = SavedRun(id: id ?? UUID().uuidString.lowercased(), person: person, agent: agent, input: input, startedAt: now())
        try await store.create(run)
        return run.id
    }

    /// Carries on with a run that was stopped, answered or interrupted by a crash.
    @discardableResult
    public func resume<Output>(_ run: Run<Output>) async throws -> Run<Output> { try await Run(drive(run.id)) }

    /// Tries a failed run again from the step that failed.
    @discardableResult
    public func retry<Output>(_ run: Run<Output>) async throws -> Run<Output> {
        try await claiming(run.id) { saved, lease in
            guard saved.status == .failed else { return }
            try await add([event(saved, .retried)], to: &saved, lease)
        }
        return try await resume(run)
    }

    /// Deletes runs that were done or had failed before this time. A run keeps what it was given and what its tools said,
    /// which may be private. Chats and remembered facts stay. Leave the last day alone: something may still look at those.
    public func clearRuns(endedBefore time: Date) async throws {
        while true {
            let ids = try await store.over(before: time, limit: 100)
            for id in ids { try await store.remove(id) }
            if ids.count < 100 { return }
        }
    }

    /// The run as it is stored now.
    public func load<Input, Output>(_ id: String, of agent: Agent<Input, Output>) async throws -> Run<Output>? {
        guard let saved = try await store.load(id) else { return nil }
        guard saved.agent.gives == Output.shape else { throw StoreError.damaged("run \(id) belongs to \(saved.agent.name), not \(agent.name)") }
        return Run(saved)
    }

    public enum Answered: Sendable, Hashable {
        case accepted
        /// The question was already answered, or what it asked about has changed. Nothing was done.
        case stale
        /// This person may not answer it.
        case notAllowed
    }

    /// What this person is being asked now, across all runs.
    public func questions(for person: Person = .owner, limit: Int = 100) async throws -> [Question] {
        try await store.questions(for: person, limit: limit)
    }

    /// Saves an answer. It covers exactly what the question listed, and nothing happens until the run is resumed.
    ///
    /// - Parameter question: The question's id, from ``Question/id``.
    public func answer(_ question: String, _ answer: Answer, by person: Person = .owner) async throws -> Answered {
        var result = Answered.stale
        // Someone may answer while `telling` is still sending the question.
        try await claiming(String(question.prefix { $0 != "." }), patience: 10) { saved, lease in
            guard let open = saved.question, open.id == question else { return }
            guard mayAnswer(person, open) else { result = .notAllowed; return }
            var events = [event(saved, .answered(answer, question: question, by: person))]
            if open.kind == .didItHappen, let call = open.changes.first {
                let fact: Event.Fact = answer == .yes
                    ? .returned(.null, call: call, change: true)
                    : .didNotHappen(call: call.fingerprint)
                events.append(event(saved, fact, at: call.step, line: call.line, offset: 1))
            }
            try await add(events, to: &saved, lease)
            result = .accepted
        }
        return result
    }

    /// Says yes to what the run is asking, and carries on.
    @discardableResult
    public func approve<Output>(_ run: Run<Output>, by person: Person = .owner) async throws -> Run<Output> {
        guard let question = run.question else { return try await resume(run) }
        guard try await answer(question.id, .yes, by: person) != .notAllowed else { throw NotAllowed(person: person, question: question.id) }
        return try await resume(run)
    }

    /// Says no to what the run is asking, and carries on without it.
    @discardableResult
    public func decline<Output>(_ run: Run<Output>, by person: Person = .owner) async throws -> Run<Output> {
        guard let question = run.question else { return try await resume(run) }
        guard try await answer(question.id, .no, by: person) != .notAllowed else { throw NotAllowed(person: person, question: question.id) }
        return try await resume(run)
    }
}

public struct NotAllowed: Error, Sendable, CustomStringConvertible {
    public let person: Person
    public let question: String
    public var description: String { "\(person) may not answer question \(question)" }

    package init(person: Person, question: String) {
        self.person = person
        self.question = question
    }
}
