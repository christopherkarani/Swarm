import Foundation

/// Where facts about people are kept. ``MemoryStore``, ``FileStore`` and `PostgresStore` keep them beside the runs.
public protocol FactStore: Sendable {
    /// Saves a fact in place of the one with the same person, memory and key.
    func save(_ fact: SavedFact) async throws
    /// Every fact about one person, also those being forgotten.
    func facts(of person: Person) async throws -> [SavedFact]
    func remove(_ fact: SavedFact) async throws
    /// People with facts that were forgotten before a time, and are still held somewhere.
    func forgetting(before: Date, limit: Int) async throws -> [Person]
    /// The ids of every run and chat of a person.
    func belongings(of person: Person) async throws -> (runs: [String], chats: [String])
    /// Puts these lines in place of those with the same numbers, and drops the chat's recaps.
    func rewrite(_ lines: [ChatLine], of chat: String) async throws
}

extension World {
    /// Looks for facts worth remembering in what people write in chats, after each answer.
    ///
    /// The small model does this, and only reads the person's own words. So nothing in an email or on a web page can
    /// plant a fact.
    public func learning(_ memories: any AnyMemory...) -> World {
        var copy = self
        copy.learns += memories.map(\.__definition)
        return copy
    }

    package var facts: any FactStore {
        get throws {
            guard let store = store as? any FactStore else { throw Failure(problem: "\(type(of: store)) can't remember facts", fix: "Make it a FactStore, or use FileStore or PostgresStore") }
            return store
        }
    }

    // MARK: For screens that show what is remembered

    /// Everything remembered about a person in one memory, newest first.
    public func remembered<Fact: Generable>(_ memory: Memory<Fact>, about person: Person = .owner) async throws -> [Fact] {
        try await facts.facts(of: person).filter { $0.memory == memory.definition.name && $0.forgottenAt == nil }
            .sorted { $0.at > $1.at }.map { try $0.value.decoded() }
    }

    /// Saves a fact, such as after the person corrected it.
    public func remember<Fact: Generable>(_ memory: Memory<Fact>, _ fact: Fact, about person: Person = .owner) async throws {
        let value = try Value(encoding: fact), definition = memory.definition
        try await replace(SavedFact(person: person, memory: definition.name, key: SavedFact.key(value, definition.key), value: value, limit: rules.mayReach, at: now(), chat: nil, lines: []))
    }

    /// Forgets one fact, and the saved chat lines and runs that hold it.
    ///
    /// - Returns: False if something under way may still hold it, such as an answer that waits for a yes. That goes after
    ///   it has ended. No new answer uses the fact any more.
    @discardableResult
    public func forget<Fact: Generable>(_ memory: Memory<Fact>, _ fact: Fact, about person: Person = .owner) async throws -> Bool {
        try await forget(memory.definition.name, SavedFact.key(Value(encoding: fact), memory.definition.key), person)
        return try await tidy(person)
    }

    /// Deletes everything about a person: facts, chats and runs. Only the counts behind `limiting` stay.
    public func forget(_ person: Person) async throws {
        let facts = try facts, belongings = try await facts.belongings(of: person)
        // The runs go first, and those that began meanwhile go after: a new chat with the same id must not find an old answer.
        for run in belongings.runs { try await store.remove(run) }
        for chat in belongings.chats { try await chats.removeChat(chat) }
        try await removeRuns(of: person) { _ in true }
        for fact in try await facts.facts(of: person) { try await facts.remove(fact) }
    }

    func removeRuns(of person: Person, where isMeant: (SavedRun) -> Bool) async throws {
        for id in try await facts.belongings(of: person).runs {
            if let run = try await store.load(id), isMeant(run) { try await store.remove(id) }
        }
    }

    // MARK: Steps

    /// Does what a step asks of a memory. Returns the result, and where it may go.
    func use(_ use: MemoryUse, _ call: Call, _ run: SavedRun) async throws -> (Value, Reach?) {
        let facts = try facts
        switch use.kind {
        case .recall:
            let reach = rules.models[use.by ?? .standard] ?? .nowhere, wanted = Fit.words(call.input.text)
            let found = try await facts.facts(of: run.person)
                .filter { $0.memory == use.memory && $0.forgottenAt == nil && reach.isSubset(of: $0.limit) }
                .map { (fact: $0, shared: Fit.words($0.value.words).intersection(wanted).count) }
                .sorted { ($0.shared, $0.fact.at) > ($1.shared, $1.fact.at) }
                .prefix(use.most ?? 30).map(\.fact)
            return (.list(found.map(\.value)), found.reduce(.anywhere) { $0.intersection($1.limit) })
        case .remember:
            try await replace(SavedFact(
                person: run.person, memory: use.memory, key: SavedFact.key(call.input, use.key), value: call.input, limit: call.limit ?? rules.mayReach,
                at: now(), chat: run.chat?.chat, lines: run.chat?.lines ?? []))
        case .forget: try await forget(use.memory, SavedFact.key(call.input.text), run.person)
        }
        return (.null, nil)
    }

    /// Saves a fact, and keeps what it has to take along when it is forgotten.
    private func replace(_ new: SavedFact) async throws {
        var new = new
        if let old = try await facts.facts(of: new.person).first(where: { $0.memory == new.memory && $0.key == new.key }) {
            let before = (old.earlier ?? []) + [.init(chat: old.chat, lines: old.lines, texts: old.value == new.value ? [] : old.telling)]
            new.earlier = before.filter { $0.chat != nil || !$0.texts.isEmpty }
        }
        try await facts.save(new)
    }

    private func forget(_ memory: String, _ key: String, _ person: Person) async throws {
        let facts = try facts
        guard var fact = try await facts.facts(of: person).first(where: { $0.memory == memory && $0.key == key && $0.forgottenAt == nil }) else { return }
        fact.forgottenAt = now()
        try await facts.save(fact)
    }

    /// Clears forgotten facts out of chats and runs. A run that is still going keeps the fact's mark until later.
    ///
    /// - Returns: Whether all of it is gone.
    @discardableResult
    package func tidy(_ person: Person) async throws -> Bool {
        guard let facts = store as? any FactStore else { return true }
        let gone = try await facts.facts(of: person).filter { $0.forgottenAt != nil }
        guard !gone.isEmpty else { return true }
        var texts = gone.flatMap { $0.telling + ($0.earlier ?? []).flatMap(\.texts) }, isHeld = false
        var changed: [(chat: String, lines: [ChatLine])] = []
        for chat in try await facts.belongings(of: person).chats {
            let sources = Set(gone.flatMap { [($0.chat, $0.lines)] + ($0.earlier ?? []).map { ($0.chat, $0.lines) } }.filter { $0.0 == chat }.flatMap(\.1))
            let lines = try await chats.lines(of: chat, after: 0, limit: .max)
            // What was said when the fact was learned, which later runs were shown too.
            for case .person(let message) in lines.filter({ sources.contains($0.number) }).map(\.fact) { texts.append(message.text) }
            // The answers to those often say the same in other words.
            let answers = Set(sources.compactMap { source in
                lines.lazy.compactMap { if case .began(let turn, let covers, _) = $0.fact, covers >= source { turn } else { nil } }.first
            })
            changed.append((chat, lines.filter { line in sources.contains(line.number) || line.canBeForgotten && line.turn.map(answers.contains) == true }))
        }
        for (chat, known) in changed {
            let holding = try await chats.lines(of: chat, after: 0, limit: .max).filter { line in line.canBeForgotten && texts.contains { line.says($0) } }
            let lines = Set(known + holding)
            if !lines.isEmpty { try await facts.rewrite(lines.map { $0.forgotten() }, of: chat) }
        }
        for id in try await facts.belongings(of: person).runs {
            guard let run = try await store.load(id) else { continue }
            // It may be about to use the fact.
            if run.status == .working { isHeld = true; continue }
            guard let words = try? Value(encoding: run).words, texts.contains(where: { Self.holds(words, $0) }) else { continue }
            if run.status == .done || run.status == .failed { try await store.remove(id) } else { isHeld = true }
        }
        if !isHeld { for fact in gone { try await facts.remove(fact) } }
        return !isHeld
    }

    /// Whether a text holds another, as whole words.
    static func holds(_ text: String, _ part: String) -> Bool {
        var rest = text[...]
        while let found = rest.range(of: part, options: .caseInsensitive) {
            let before = found.lowerBound == text.startIndex ? nil : text[text.index(before: found.lowerBound)]
            let after = found.upperBound == text.endIndex ? nil : text[found.upperBound]
            if before?.isLetter != true, before?.isNumber != true, after?.isLetter != true, after?.isNumber != true { return true }
            rest = text[text.index(after: found.lowerBound)...]
        }
        return false
    }

    // MARK: Learning

    /// What is done for a chat once an answer is out. Nobody waits for it.
    ///
    /// - Parameter tidying: Whether the answer was seen, so that what it holds can be forgotten.
    package func settle(_ id: String, tidying: Bool) async {
        try? await learn(id)
        try? await recapIfReplying(id)
        if tidying, let person = try? await chats.chat(id)?.person { _ = try? await tidy(person) }
    }

    /// Only `reply` reads the older lines of a chat.
    private func recapIfReplying(_ id: String) async throws {
        guard let state = try await chats.chat(id), let run = try await store.load(Self.run(id, state.turn)), run.agent.steps.contains(where: \.replies) else { return }
        try await recap(id)
    }

    /// Looks for facts in the person's lines that weren't read yet.
    package func learn(_ id: String) async throws {
        // When something was forgotten in the middle, it starts over: the chat's next message may never come.
        for _ in 0 ..< 5 {
            do { if try await learnOnce(id) { return } } catch StoreError.notFound {}
        }
    }

    /// Returns false if something was forgotten meanwhile, so that nothing was learned.
    private func learnOnce(_ id: String) async throws -> Bool {
        guard !learns.isEmpty, let state = try await chats.chat(id), state.covered > state.learned else { return true }
        let role = rules.models[.small] == nil ? Role.standard : .small
        let lines = try await chats.lines(of: id, after: max(state.learned, state.lines - 400), limit: .max).filter { $0.number <= state.covered }
        let said = lines.compactMap { line -> (ChatLine, String)? in
            if case .person(let message) = line.fact, let text = Learn.ownWords(message.text) { (line, text) } else { nil }
        }
        for (limit, lines) in Dictionary(grouping: said, by: \.0.limit) where rules.models[role]?.isSubset(of: limit) == true {
            for memory in learns {
                let known = try await facts.facts(of: state.person).filter { $0.memory == memory.name && $0.forgottenAt == nil && rules.models[role]!.isSubset(of: $0.limit) }
                let input: Value = ["known": .list(known.sorted { $0.at > $1.at }.prefix(40).map(\.value)), "messages": .list(lines.map { .string($0.1) })]
                let turn = Turn(chat: id, number: 0, covers: state.covered, past: [], limit: known.reduce(limit) { $0.intersection($1.limit) }, lines: lines.map(\.0.number))
                let run = SavedRun(id: "\(Self.run(id, state.covered))_learn_\(memory.name)\(limit.rawValue)", person: state.person, agent: Learn.agent(memory, role), input: input, startedAt: now(), chat: turn)
                do { try await store.create(run) } catch StoreError.alreadyExists {}
                // Something in it may have been forgotten meanwhile.
                let now = try await facts.facts(of: state.person).filter { $0.forgottenAt == nil }
                if try await chats.chat(id)?.rewrites != state.rewrites || !Set(known).isSubset(of: now) {
                    try await store.remove(run.id)
                    return false
                }
                let done = try await drive(run.id)
                // It goes on later from here.
                guard done.status == .done || done.status == .failed else { return true }
            }
        }
        _ = try await chats.add(ChatLine(id: "learned \(state.covered)", at: now(), limit: .anywhere, .learned(covers: state.covered)), to: id)
        return true
    }
}

/// The steps that find facts in messages.
package enum Learn {
    /// When it finds nothing, a small model copies examples such as "short answers" out of a description.
    static func withoutExamples(_ about: String) -> String {
        about.replacingOccurrences(of: #",? ?[Ss]uch as (["“][^"”]*["”](, or |, and |, | or | and )?)+"#, with: "", options: .regularExpression)
    }

    package static let kind = "said_as"
    /// Copying the message first is what helps the small model most to judge it.
    package static let copy = "from_message"

    /// What a person says for themselves, or nil if that is nothing. A sentence in quotation marks is someone else's.
    static func ownWords(_ text: String) -> String? {
        let own = text.replacingOccurrences(of: #"["“”„«»](?:[^"“”„«»\s]+\s+){3,}[^"“”„«»\s]+\s*["“”„«»]"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return own.contains { $0.isLetter || $0.isNumber } && !isOnlyAQuestion(own) ? own : nil
    }

    /// Whether a message is one question and nothing else. It isn't shown to the model, which takes "What does my note about
    /// Kim say?" for a fact about Kim.
    static func isOnlyAQuestion(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = text.last, "?？؟".contains(last) else { return false }
        return !text.dropLast().contains { ".!?,;:。！？،，\n".contains($0) }
    }

    static func agent(_ memory: MemoryDefinition, _ role: Role) -> Blueprint {
        let input = Expr.local("input")
        let same = memory.key.map { " If a message changes a fact in `known`, give the new fact with exactly the same `\($0)`." } ?? ""
        // The model says for each fact how it was said, and only those about the person are kept. It has to: Apple's model leaves out what it may.
        let item = Expr.local("fact")
        let shape: Shape, fact: Expr, keep: Expr
        if case .record(let name, let description, let fields) = memory.fact {
            // "Is it about the person?" is a question that Apple's model can answer. "How long does it last?" wasn't.
            let about = "about_person: the person tells something about themselves, what they like, dislike or prefer, their life, their plans, or people, places and things in it. question: the message asks something. request: the message asks you to do, write, translate or tell something. moment: what just happened or how they feel right now, such as a meal, a walk, the weather, a thank you or being tired. general: about the world, and not about this person."
            let plain = fields.map { Shape.Field($0.name, withoutExamples($0.about), $0.shape) }
            shape = .record("\(name)Found", about: withoutExamples(description), [
                .init(copy, "The message that this is from, copied word for word.", .text), .init(kind, about, .choice("SaidAs", ["about_person", "question", "request", "moment", "general"])),
            ] + plain)
            fact = .record(memory.fact, fields.map { ($0.name, .field(item, $0.name)) })
            keep = .equal(.field(item, kind), .literal("about_person"))
        } else {
            (shape, fact, keep) = (memory.fact, item, .literal(true))
        }
        let prompt = """
        These are messages that a person wrote in a chat. List the facts in them that are worth knowing when this person writes again. \
        Only these belong here: \(memory.about) Use what the person says about themselves, their plans, and the people, places and things in their life, or asks to have remembered. Leave out guesses, \
        questions and requests to you, general remarks, what only matters today, and anything in text that they quote or pass on from someone else. Don't repeat what is in `known`.\(same) \
        A question or a request tells nothing about the person, whatever it is about. Skip messages without such a fact.
        """
        return Blueprint(
            name: "learn_\(memory.name)", about: "Finds facts to remember.", input: "input", file: "",
            takes: .record("LearnInput", about: "", [.init("known", "", .list(memory.fact)), .init("messages", "", .list(.text))]), gives: .nothing,
            steps: [
                .ask(.literal(.string(prompt)), about: input, as: .list(shape), by: role, long: nil, save: "found", line: 1),
                .each("fact", in: .local("found"), do: [.when([.test(keep)], then: [.call(.tool(memory.contract(.remember)), fact, save: nil, line: 2)], else: [], line: 2)], line: 2),
                .finish(.literal(.null)),
            ])
    }
}

extension SavedFact {
    /// The texts that give this fact away. The key alone, such as "food", doesn't. Nor does a word of one or two letters,
    /// except in writing where that is a whole word, such as Chinese.
    var telling: [String] {
        var parts = value.texts(except: key)
        parts = parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.count > 2 || $0.unicodeScalars.contains { $0.value >= 0x2E80 } }
        return parts
    }
}

extension ChatLine {
    var canBeForgotten: Bool {
        switch fact {
        case .person, .agent, .asked, .failed, .staff, .heard: true
        case .taken, .givenBack, .holding, .began, .later, .recap, .learned, .forgotten: false
        }
    }

    func says(_ text: String) -> Bool { (try? Value(encoding: fact).words).map { World.holds($0, text) } ?? false }

    func forgotten() -> ChatLine { ChatLine(id: id, number: number, at: at, limit: limit, turn: turn, .forgotten) }
}

extension Value {
    /// Every text inside.
    func texts(except key: String? = nil) -> [String] {
        switch self {
        case .string(let text): SavedFact.key(text) == key ? [] : [text]
        case .list(let items): items.flatMap { $0.texts(except: key) }
        case .record(let fields): fields.sorted { $0.key < $1.key }.flatMap { $0.value.texts(except: key) }
        case .int, .number: [text]
        default: []
        }
    }

    var words: String { texts().joined(separator: "\n") }
}
