import Foundation

/// A conversation between one person and an agent, saved as it goes.
///
/// Every answer is a run of its own, so it is saved, explained and replayed like any other.
///
/// ```swift
/// let chat = world.chat("shop-4711", with: shopHelper, for: customer)
/// for try await update in chat.send("Where is my order?") {
///     switch update {
///     case .text(let soFar): show(soFar)           // grows while the model writes
///     case .question(let question): ask(question)  // changes waiting for a yes
///     case .done(let answer): finish(answer)
///     case .paused(let why): note(why)             // carries on later
///     }
/// }
/// ```
public struct Chat: Sendable {
    public enum Update: Sendable, Hashable {
        /// The answer so far. Show it in place of the one before. It isn't saved yet.
        case text(String)
        /// The answer waits for a yes. Give it with ``Chat/answer(_:_:by:)``, or through the `World`.
        case question(Question)
        case done(String)
        /// Saved for later, such as when the model can't be reached. ``Chat/carryOn()`` tries again.
        case paused(String)
    }

    public let id: String
    public let person: Person
    private let world: World
    private let agent: Agent<Message, String>
    /// The message that is being saved. The next one waits for it, so they stay in order.
    private let saving = Locked<Task<Void, Never>?>(nil)

    init(_ id: String, _ world: World, _ agent: Agent<Message, String>, _ person: Person) {
        self.id = id
        self.world = world
        self.agent = agent
        self.person = person
    }

    /// Saves a message and answers it. Leaving the loop early doesn't lose anything: the answer is still saved.
    ///
    /// - Parameter id: The message's own id, such as the one a messaging service gave it. The same id twice is
    ///   answered once.
    public func send(_ message: Message, id: String? = nil) -> AsyncThrowingStream<Update, any Error> {
        let saved = saving.with { last in
            let before = last
            let task = Task {
                await before?.value
                return try await world.receive(message, in: self.id, of: agent, from: person, id: id)
            }
            last = Task { _ = await task.result }
            return task
        }
        return following { yield in
            guard let line = try await saved.value else { return }
            try await follow({ $0 >= line.number }, yield)
        }
    }

    public func send(_ text: String, id: String? = nil) -> AsyncThrowingStream<Update, any Error> { send(Message(text), id: id) }

    /// Answers a question this chat asked, and goes on with the turn that asked it.
    public func answer(_ question: Question, _ answer: Answer, by person: Person? = nil) -> AsyncThrowingStream<Update, any Error> {
        following { yield in
            let who = person ?? self.person
            guard try await world.answer(question.id, answer, by: who) != .notAllowed else { throw NotAllowed(person: who, question: question.id) }
            try await finish(question.run, yield)
        }
    }

    /// Goes on with whatever was left open when the app last closed.
    public func carryOn() -> AsyncThrowingStream<Update, any Error> {
        following { yield in
            guard let state = try await world.chats.chat(id) else { return }
            // What the person said last may not have been looked through for facts before the app closed.
            guard state.isBusy || state.hasUnanswered else { Task { await world.settle(id, tidying: true) }; return }
            try await follow({ $0 >= (state.hasUnanswered ? state.newest : state.covered) }, yield)
        }
    }

    /// Goes on with one answer that was paused.
    public func carryOn(_ run: String) -> AsyncThrowingStream<Update, any Error> { following { yield in try await finish(run, yield) } }

    /// Everything said so far, oldest first.
    public func lines(after number: Int = 0, limit: Int = 10000) async throws -> [ChatLine] { try await world.chats.lines(of: id, after: number, limit: limit) }

    /// Deletes everything that was said here, with its answers and their runs. What is remembered about the person stays.
    /// The next message begins the chat again.
    public func clear() async throws {
        // The runs go first, and those of an answer that began meanwhile go after. A new chat counts its answers from 1
        // again, and must not find an old one.
        try await world.removeRuns(of: person) { $0.chat?.chat == id }
        try await world.chats.removeChat(id)
        try await world.removeRuns(of: person) { $0.chat?.chat == id }
    }

    /// Ends the answer that is being made, because the person talks. Only what they heard stays.
    func cut(heard: String) async throws {
        guard let state = try await world.chats.chat(id), state.turn > 0 else { return }
        if state.isBusy { world.cut(World.run(id, state.turn), to: heard) }
    }

    /// Notes that only a part of the last answer was heard.
    func note(heard: String) async throws {
        guard let state = try await world.chats.chat(id), state.turn > 0, !state.isBusy else { return }
        _ = try await world.chats.add(ChatLine(id: "heard \(state.turn)", at: world.now(), limit: .nowhere, turn: state.turn, .heard(heard)), to: id)
    }

    // MARK: Following

    private func following(_ body: @escaping @Sendable (@escaping @Sendable (Update) -> Void) async throws -> Void) -> AsyncThrowingStream<Update, any Error> {
        let (stream, send) = AsyncThrowingStream.makeStream(of: Update.self)
        // Not tied to the reader, so that closing a screen doesn't cut an answer off.
        Task {
            do {
                try await body { send.yield($0) }
                send.finish()
            } catch {
                send.finish(throwing: error)
            }
        }
        return stream
    }

    /// Works on turns until the one that covers this line has come to rest.
    private func follow(_ covers: (Int) -> Bool, _ yield: @escaping @Sendable (Update) -> Void) async throws {
        var wait = 0.05
        while true {
            guard let run = try await world.advance(id, agent) else {
                guard let state = try await world.chats.chat(id) else { return }
                // Someone else began and finished it.
                if let found = try await outcome(covers) { return yield(found) }
                if let holder = state.holder { return yield(.paused("\(holder) answers this chat now")) }
                if !state.isBusy, !state.hasUnanswered { return }
                continue
            }
            let isLast = covers(run.covers)
            do {
                let result = try await drive(run.id, isLast ? yield : nil)
                if result.status == .working { continue }
                if result.status == .done { Task { await world.settle(id, tidying: true) } }
                if isLast || result.status == .stopped && result.question == nil && !result.isSleeping { return try report(result, yield) }
                wait = 0.05
            } catch StoreError.busy {
                // Another process is on it.
                try await Task.sleep(for: .seconds(wait))
                wait = min(wait * 2, 1)
            }
        }
    }

    private func outcome(_ covers: (Int) -> Bool) async throws -> Update? {
        let lines = try await lines()
        for case .began(let turn, let last, let run) in lines.map(\.fact) where covers(last) {
            guard lines.contains(where: { $0.turn == turn }), let saved = try await world.store.load(run) else { continue }
            var update: Update?
            try report(saved) { update = $0 }
            return update
        }
        return nil
    }

    private func finish(_ run: String, _ yield: @escaping @Sendable (Update) -> Void) async throws {
        while true {
            do { return try await report(drive(run, yield), yield) } catch StoreError.busy { try await Task.sleep(for: .milliseconds(100)) }
        }
    }

    private func drive(_ run: String, _ yield: (@Sendable (Update) -> Void)?) async throws -> SavedRun {
        guard let yield else { return try await world.drive(run) }
        return try await world.previewing { yield(.text($1)) }.drive(run)
    }

    private func report(_ run: SavedRun, _ yield: (Update) -> Void) throws {
        switch run.events.last?.fact {
        case .finished(let value)?: yield(.done(value.text))
        case .waiting(let question)?: yield(.question(question))
        case .ended(let failure)?: throw failure
        case .sleeping(let until)?: yield(.paused("Waiting until \(until.formatted(.iso8601))"))
        case .stopped(let why, _)?: yield(.paused(why))
        default: break
        }
    }
}

extension SavedRun {
    var isSleeping: Bool { if case .sleeping? = events.last?.fact { true } else { false } }
}

extension World {
    /// Opens a chat. Nothing is saved until the first message.
    ///
    /// - Parameter id: The same id is the same chat, also after a restart.
    public func chat(_ id: String, with agent: Agent<Message, String>, for person: Person = .owner) -> Chat { Chat(id, self, agent, person) }

    /// Saves a message without answering it. A `Worker` then does. Returns nil if this message was already there.
    @discardableResult
    public func receive(_ message: Message, in chat: String, of agent: Agent<Message, String>, from person: Person, id: String? = nil) async throws -> ChatLine? {
        try await receive(message, in: chat, of: agent, from: person, id: id, on: nil, called: nil)
    }

    package func receive(_ message: Message, in chat: String, of agent: Agent<Message, String>, from person: Person, id: String?, on service: String?, called name: String?) async throws -> ChatLine? {
        let problems = check(agent)
        if !problems.isEmpty { throw Problems(problems) }
        let state = try await chats.open(ChatState(id: chat, person: person, agent: agent.name, service: service, name: name))
        guard state.person == person else { throw NotAllowed(person: person, question: "chat \(chat)") }
        try await allowMessage(from: person)
        let line = try await chats.add(ChatLine(id: "in \(id ?? UUID().uuidString)", at: now(), limit: rules.mayReach, .person(message)), to: chat)
        if line != nil { try await countMessage(from: person) }
        return line
    }

    package var chats: any ChatStore {
        get throws {
            guard let store = store as? any ChatStore else { throw Failure(problem: "\(type(of: store)) can't keep chats", fix: "Make it a ChatStore, or use FileStore or PostgresStore") }
            return store
        }
    }

    /// Begins the next turn of a chat, or finds the one under way. Returns nil if there is nothing to answer.
    ///
    /// Every step can be cut off and done again: the run's id comes from the turn's number, so two processes
    /// can't both begin it, and the run itself says which messages it covers.
    package func advance(_ id: String, _ agent: any AnyAgent) async throws -> (id: String, covers: Int)? {
        let chats = try chats
        guard let state = try await chats.chat(id) else { return nil }
        if state.isBusy { return (Self.run(id, state.turn), state.covered) }
        guard state.isReady else { return nil }
        let number = state.turn + 1, run = Self.run(id, number)
        let recapped = state.recaps?.map(\.covers).min() ?? 0
        let lines = try await chats.lines(of: id, after: min(state.covered, max(recapped, state.lines - 400)), limit: .max)
        var new: [Message] = []
        var covers = state.covered, answers: [Int] = []
        for line in lines where line.number > state.covered {
            if case .person(let message) = line.fact { new.append(message); covers = line.number; answers.append(line.number) }
        }
        let turn = Turn(chat: id, number: number, covers: covers, past: Self.past(lines, state), recaps: state.recaps, lines: answers)
        let saved = try SavedRun(id: run, person: state.person, agent: agent.blueprint, input: Value(encoding: Message.joined(new)), startedAt: now(), chat: turn)
        do {
            try await store.create(saved)
            if try await chats.chat(id)?.rewrites != state.rewrites {
                // Something in it was forgotten meanwhile.
                try await store.remove(run)
                return try await advance(id, agent)
            }
        } catch StoreError.alreadyExists {
            // Someone was faster, or died right after this.
            covers = try await store.load(run)?.chat?.covers ?? covers
        }
        _ = try await chats.add(ChatLine(id: "began \(number)", at: now(), limit: .anywhere, .began(turn: number, covers: covers, run: run)), to: id)
        return (run, covers)
    }

    package static func run(_ chat: String, _ number: Int) -> String { "chat_\(FileStore.safe(chat))_\(number)" }

    /// What a model is shown of the lines before the newest messages.
    private static func past(_ lines: [ChatLine], _ state: ChatState) -> [Turn.Past] { shown(lines, state).map(\.1) }

    private static func shown(_ lines: [ChatLine], _ state: ChatState) -> [(Int, Turn.Past)] {
        let settled = Set(lines.compactMap { line -> String? in
            switch line.fact {
            case .agent(_, let run), .failed(_, let run): run
            default: nil
            }
        })
        let heard = Dictionary(lines.compactMap { line in
            if case .heard(let text) = line.fact, let turn = line.turn { (turn, text) } else { nil }
        }) { _, last in last }
        return lines.compactMap { line in
            // Its facts stand in for it.
            if state.recaps?.contains(where: { $0.limit == line.limit && $0.covers >= line.number }) == true { return nil }
            let said: Said
            switch line.fact {
            case .person(let message):
                guard line.number <= state.covered else { return nil }
                let pictures = message.images.map { "(sent \($0.count == 1 ? "a picture" : "\($0.count) pictures"))" }
                said = Said(.person, [message.text, pictures ?? ""].filter { !$0.isEmpty }.joined(separator: " "))
            case .agent(let text, _):
                let part = line.turn.flatMap { heard[$0] }
                said = Said(.agent, part.map { $0.isEmpty ? "(The person spoke before this was heard)" : "\($0)… (the person interrupted here)" } ?? text)
            case .asked(let question):
                guard !settled.contains(question.run) else { return nil }
                said = Said(.note, Conversation.waiting + question.changes.map { "\($0.tool) \($0.input.json)" }.joined(separator: ", "))
            case .failed: said = Said(.note, "That message got no answer, because something went wrong")
            case .began, .later, .recap, .learned, .forgotten, .taken, .givenBack, .holding, .heard: return nil
            case .staff(let text): said = Said(.agent, "(Written by a person in your place) \(text)")
            }
            return (line.number, Turn.Past(said: said, limit: line.limit, outside: line.outside))
        }
    }

    /// Turns older lines into facts, before they get too long to show. Nobody waits for this: if it is late or
    /// fails, the next answer does it for itself.
    ///
    /// Lines with different limits are recapped apart, so that facts from private ones stay as private.
    package func recap(_ id: String) async throws {
        guard let state = try await chats.chat(id) else { return }
        let holds = min(rules.holds[.standard] ?? .max, 48000), role = rules.models[.small] == nil ? Role.standard : .small
        let recapped = state.recaps?.map(\.covers).min() ?? 0
        let all = Self.shown(try await chats.lines(of: id, after: max(recapped, state.lines - 400), limit: .max), state)
            .filter { !($0.1.said.who == .note && $0.1.said.text.hasPrefix(Conversation.waiting)) }
        for (limit, lines) in Dictionary(grouping: all, by: \.1.limit) {
            let sizes = lines.map { Fit.tokens($0.1.said.text) + 6 }
            guard lines.count > 4, sizes.reduce(0, +) > holds / 4, rules.models[role]?.isSubset(of: limit) == true else { continue }
            // The newest stay as they were said.
            var kept = 0, end = lines.count
            while end > 0, lines.count - end < 4 || kept + sizes[end - 1] < holds / 10 { kept += sizes[end - 1]; end -= 1 }
            guard end > 0 else { continue }
            let covers = lines[end - 1].0
            let input = Value.string(Fit.written(lines[..<end].map(\.1.said)))
            let isOutside = lines[..<end].contains { $0.1.outside == true } || state.recaps?.contains { $0.limit == limit && $0.outside == true } == true
            let run = SavedRun(id: "\(Self.run(id, covers))_recap\(limit.rawValue)", person: state.person, agent: Recap.agent(role), input: input, startedAt: now(),
                               chat: Turn(chat: id, number: 0, covers: covers, past: [], limit: limit, outside: isOutside ? true : nil))
            do { try await store.create(run) } catch StoreError.alreadyExists {}
            if try await chats.chat(id)?.rewrites != state.rewrites { return try await store.remove(run.id) }
            _ = try await drive(run.id)
        }
    }

    /// Writes how a turn ended into its chat, before the run itself says so. A crash in between writes it again,
    /// and the line's id keeps the second one out.
    func tell(_ run: SavedRun, _ fact: ChatLine.Fact, _ limit: Reach? = nil, _ outside: Bool = false) async throws {
        guard let turn = run.chat else {
            switch fact {
            case .asked(let question): try await telling?(News(kind: .question(question), run: run))
            case .failed(let failure, _): try await telling?(News(kind: .failed(failure), run: run))
            default: break
            }
            return
        }
        if turn.number == 0 {
            // For a recap: if it fails, the lines simply stay.
            guard run.agent.name == Recap.name, case .agent = fact, case .finish(.list(let facts), _, _, _) = next(run, rules) else { return }
            let limit = turn.limit ?? rules.mayReach
            let known = try await chats.chat(turn.chat)?.recaps?.first { $0.limit == limit && $0.covers < turn.covers }?.facts ?? []
            _ = try await chats.add(ChatLine(id: "recap \(run.id)", at: now(), limit: limit, outside: turn.outside, .recap(Recap.joined(known, facts.map(\.text)), covers: turn.covers, run: run.id)), to: turn.chat)
            return
        }
        let id = switch fact {
        case .asked(let question): "asked \(question.id)"
        case .later(let date, _): "later \(turn.number) \(date.timeIntervalSince1970)"
        case .failed: "failed \(turn.number) \(run.events.count)"
        default: "answer \(turn.number)"
        }
        _ = try await chats.add(ChatLine(id: id, at: now(), limit: limit ?? rules.mayReach, turn: turn.number, outside: outside ? true : nil, fact), to: turn.chat)
    }
}
