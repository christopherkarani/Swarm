import Foundation

/// What a run needs next.
public enum Action: Sendable, Hashable {
    /// Model replies and reads that can happen together, or a single change.
    case perform([Work])
    case wait(Question)
    /// `limit` is where the result may go. `outside` says whether others had a say in it.
    case finish(Value, madeFrom: [Int], limit: Reach, outside: Bool)
    case sleep(Pause, step: String, line: Int)
    case fail(Failure)
}

/// How long an agent waits.
public enum Pause: Sendable, Hashable {
    case until(Date)
    case seconds(Int)
}

public enum Work: Sendable, Hashable {
    case reply(ModelRequest, by: Role, step: String, line: Int, madeFrom: [Int])
    case read(Call)
    case change(Call)
    /// Find out whether a change that was cut off was made.
    case settle(Call)
}

/// Decides what a run does next.
///
/// This uses no clock, network, storage or randomness: the same run and rules always give the same
/// action. It walks the agent from the start each time, taking every result it can from the saved
/// events, and stops where something has to happen in the world.
///
/// When it meets a change that needs a yes, it notes the change and keeps walking, so that one
/// question covers everything the agent is about to do.
public func next(_ run: SavedRun, _ rules: Rules) -> Action {
    var walk = Walk(run: run, rules: rules)
    return walk.action()
}

private struct Walk {
    enum Flow {
        case next
        case finished(Tracked)
        case failed(Failure)
        /// Nothing further can be known yet.
        case blocked
    }

    enum Outcome {
        case known(Tracked)
        case unknown
        case failed(Failure)
        case blocked
    }

    let run: SavedRun
    let rules: Rules
    let history: History

    /// Changes already made, among the steps walked so far.
    var changesMade = 0
    var pending: [Work] = []
    /// Changes waiting for a yes.
    var held: [Call] = []
    var cutOff: Call?
    var sleep: Action?
    /// Whether something after a held change couldn't be worked out.
    var isPartial = false
    /// Whether the failure under way is a person's no. Nothing works around that, except a model in `pursue`.
    var saidNo = false
    /// What decided that these steps run at all.
    var reason = Tracked(value: .null)

    init(run: SavedRun, rules: Rules) {
        self.run = run
        self.rules = rules
        history = History(run)
    }

    mutating func action() -> Action {
        var locals = [run.agent.input: Tracked(value: run.input, from: [0], limit: rules.mayReach.intersection(run.chat?.limit ?? .anywhere))]
        let flow = walk(run.agent.steps, "", &locals)
        if !pending.isEmpty { return .perform(pending) }
        if let cutOff { return .wait(question(.didItHappen, [cutOff], complete: true)) }
        if !held.isEmpty {
            var complete = !isPartial
            if case .failed = flow { complete = false }
            if case .blocked = flow { complete = false }
            return .wait(question(.approve, held, complete: complete))
        }
        if let sleep { return sleep }
        switch flow {
        case .next: return .finish(.null, madeFrom: [], limit: .anywhere, outside: false)
        case .finished(let result):
            guard let value = result.value else { break }
            return .finish(value, madeFrom: result.from.sorted(), limit: result.limit, outside: result.outside)
        case .failed(let failure): return .fail(failure)
        case .blocked: break
        }
        return .fail(Failure(problem: "The run can't go on, because a step needs a value that no step gives", fix: "Run World.check on this agent"))
    }

    private func question(_ kind: Question.Kind, _ changes: [Call], complete: Bool) -> Question {
        // One question goes to one person. Someone else's changes are asked about after it.
        let person = asked(about: changes[0].tool)
        let theirs = changes.filter { asked(about: $0.tool) == person }
        let id = Fingerprint(of: [kind.rawValue, "\(history.answers)"] + theirs.map(\.fingerprint.description))
        return Question(id: "\(run.id).\(id)", kind: kind, person: person, agent: run.agent.name, changes: theirs, isComplete: complete && theirs.count == changes.count)
    }

    private func asked(about tool: String) -> Person {
        if let person = rules.asks[tool] { return person == .whoeverAsks ? run.person : person }
        // What is remembered about someone is theirs to decide about.
        return tool.hasPrefix("forget_") || tool.hasPrefix("remember_") ? run.person : rules.asksUnlessSaid ?? run.person
    }

    // MARK: Steps

    private mutating func walk(_ steps: [Step], _ path: String, _ locals: inout [String: Tracked]) -> Flow {
        for (index, step) in steps.enumerated() {
            let before = reason
            let flow = take(step, "\(path)\(index)", &locals)
            // If this step could have ended the run, everything after it depends on what it looked at.
            if !step.canLeave { reason = before }
            if case .next = flow { continue }
            return flow
        }
        return .next
    }

    /// Something needed here isn't known. More may be known once the pending work is done.
    private mutating func stuck() -> Flow {
        isPartial = true
        return .blocked
    }

    private mutating func take(_ step: Step, _ id: String, _ locals: inout [String: Tracked]) -> Flow {
        do {
            return try steps(step, id, &locals)
        } catch let failure as Failure {
            return fail(Failure(line: failure.line == 0 ? step.line : failure.line, problem: failure.problem, fix: failure.fix))
        } catch {
            return fail(Failure(line: step.line, problem: "\(error)"))
        }
    }

    private mutating func fail(_ failure: Failure) -> Flow {
        // An earlier step may still change what happens here.
        pending.isEmpty ? .failed(failure) : stuck()
    }

    private mutating func save(_ outcome: Outcome, as name: String?, _ locals: inout [String: Tracked]) -> Flow {
        switch outcome {
        case .known(let value):
            if let name { locals[name] = value }
            return .next
        case .unknown:
            if let name { locals[name] = .unknown }
            return .next
        case .failed(let failure): return fail(failure)
        case .blocked: return .blocked
        }
    }

    private mutating func steps(_ step: Step, _ id: String, _ locals: inout [String: Tracked]) throws -> Flow {
        switch step {
        case .set(let name, let value):
            locals[name] = try value.evaluate(locals)
            return .next
        case .finish(let value):
            var result = try value.evaluate(locals)
            result.absorb(reason)
            return .finished(result)
        case .require(let test, let why, let line):
            let result = try test.evaluate(locals)
            guard let met = result.value else { return stuck() }
            reason.absorb(result)
            if met == true { return .next }
            let text = try why.evaluate(locals).value?.text ?? ""
            return fail(Failure(line: line, problem: text.isEmpty ? "A requirement wasn't met" : text))

        case .call(let callee, let input, let name, let line):
            var argument = try input.evaluate(locals)
            switch callee {
            case .tool(let contract):
                // A whole message has pictures too, and only its words are looked for.
                if contract.memory?.kind == .recall, let text = argument.value?["text"] { argument.value = text }
                return save(use(contract, argument, id, line), as: name, &locals)
            case .agent(let agent):
                var inner = [agent.input: argument]
                return finish(walk(agent.steps, "\(id)/", &inner), as: name, &locals)
            }
        case .ask(let prompt, let about, let shape, let role, let long, let name, let line):
            let text = try prompt.evaluate(locals), material = try about?.evaluate(locals)
            return save(ask(text, material, shape, role, long, id, line), as: name, &locals)
        case .pursue(let goal, let about, let tools, let limit, let shape, let role, let name, let line):
            let text = try goal.evaluate(locals), material = try about?.evaluate(locals)
            return save(pursue(text, material, shape, tools, limit, role, id, line), as: name, &locals)
        case .reply(let instructions, let message, let knowing, let tools, let limit, let role, let name, let line):
            let text = try instructions.evaluate(locals), said = try message.evaluate(locals), known = try knowing?.evaluate(locals)
            return save(reply(text, said, known, tools, limit, role, id, line), as: name, &locals)
        case .pause(let until, let seconds, let line):
            if history.woke.contains(id) { return .next }
            let time = try until?.evaluate(locals), length = try seconds?.evaluate(locals)
            guard let value = (time ?? length)?.value else { return stuck() }
            guard pending.isEmpty, held.isEmpty else { return .blocked }
            let pause: Pause
            if let known = history.sleeping[id] {
                pause = .until(known)
            } else if case .int(let seconds) = value {
                pause = .seconds(seconds)
            } else {
                guard let date = try? value.decoded(as: Date.self) else { throw Failure(line: line, problem: "\(value.json) isn't a time to wait for") }
                pause = .until(date)
            }
            sleep = .sleep(pause, step: id, line: line)
            return .blocked

        case .when(let conditions, let then, let otherwise, _):
            var inner = locals
            var met = true
            for condition in conditions where met {
                switch condition {
                case .test(let test):
                    let result = try test.evaluate(inner)
                    guard let value = result.value else { return stuck() }
                    reason.absorb(result)
                    met = value == true
                case .bind(let name, let value):
                    let result = try value.evaluate(inner)
                    guard let found = result.value else { return stuck() }
                    reason.absorb(result)
                    inner[name] = result
                    met = found != .null
                }
            }
            // `guard let` keeps its names for the steps after it.
            if met, then.isEmpty { locals = inner; return .next }
            var branch = met ? inner : locals
            return walk(met ? then : otherwise, met ? "\(id).then." : "\(id).else.", &branch)
        case .choose(let subject, let cases, let otherwise, _):
            let result = try subject.evaluate(locals)
            guard let value = result.value else { return stuck() }
            reason.absorb(result)
            var inner = locals
            for (index, choice) in cases.enumerated() {
                for candidate in choice.values {
                    guard let match = try candidate.evaluate(locals).value else { return stuck() }
                    if match == value { return walk(choice.steps, "\(id).case\(index).", &inner) }
                }
            }
            return walk(otherwise ?? [], "\(id).default.", &inner)
        case .each(let name, let items, let body, let line):
            let list = try items.evaluate(locals)
            guard let value = list.value else { return stuck() }
            guard case .list(let all) = value else { throw Failure(line: line, problem: "This isn't a list: \(value.json.prefix(60))") }
            reason.absorb(list)
            for (index, item) in all.enumerated() {
                var inner = locals
                inner[name] = list.with(item)
                let flow = walk(body, "\(id)[\(index)].", &inner)
                guard case .next = flow else { return flow }
            }
            return .next

        case .collect(let items, let parameter, let body, let name, let line):
            let list = try items.evaluate(locals)
            guard let value = list.value else { return stuck() }
            guard case .list(let all) = value else { throw Failure(line: line, problem: "This isn't a list: \(value.json.prefix(60))") }
            var results: [Value]? = []
            var collected = list
            for (index, item) in all.enumerated() {
                var inner = locals
                inner[parameter] = list.with(item)
                switch walk(body, "\(id)[\(index)].", &inner) {
                case .next: break
                case .finished(let result):
                    // A result that is left out still says something about the list.
                    collected.absorb(result)
                    if let value = result.value { if value != .null { results?.append(value) } } else { results = nil }
                case .failed(let failure): return fail(failure)
                case .blocked: return .blocked
                }
            }
            collected.value = results.map(Value.list)
            if let name { locals[name] = collected }
            return .next
        case .improve(let start, let limit, let parameter, let body, let name, _):
            var current = try start.evaluate(locals)
            rounds: for round in 0 ..< max(0, limit) {
                var inner = locals
                inner[parameter] = current
                switch walk(body, "\(id)[\(round)].", &inner) {
                case .next: break rounds
                case .finished(let better):
                    guard let value = better.value else { return stuck() }
                    current.absorb(better)
                    if value == .null { break rounds }
                    current.value = value
                case .failed(let failure): return fail(failure)
                case .blocked: return .blocked
                }
            }
            if let name { locals[name] = current }
            return .next
        case .attempt(let first, let second, let name, _):
            var inner = locals
            let flow = walk(first, "\(id).try.", &inner)
            guard case .failed = flow, !saidNo else { return finish(flow, as: name, &locals) }
            inner = locals
            return finish(walk(second, "\(id).otherwise.", &inner), as: name, &locals)
        }
    }

    /// Ends a nested list of steps, and names what it returned.
    private mutating func finish(_ flow: Flow, as name: String?, _ locals: inout [String: Tracked]) -> Flow {
        switch flow {
        case .next: if let name { locals[name] = Tracked(value: .null) }
        case .finished(let value): if let name { locals[name] = value }
        case .failed, .blocked: return flow
        }
        return .next
    }

    // MARK: Models

    private enum Replied {
        case known(ModelReply, Tracked)
        case unknown
        case failed(Failure)

        func map(_ answer: (ModelReply) -> Value?) -> Outcome {
            switch self {
            case .known(let reply, let source): .known(source.with(answer(reply) ?? .null))
            case .unknown: .unknown
            case .failed(let failure): .failed(failure)
            }
        }
    }

    private mutating func reply(
        _ prompt: Tracked, _ about: Tracked?, _ wants: Shape, _ tools: [Contract], _ turns: [ModelRequest.Turn], _ mustAnswer: Bool,
        _ role: Role, _ id: String, _ line: Int, _ conversation: Conversation? = nil
    ) -> (Replied, Tracked) {
        var source = prompt
        source.absorb(reason)
        if let about { source.absorb(about) }
        guard let text = prompt.value?.text, about == nil || about?.value != nil else {
            if pending.isEmpty { isPartial = true }
            return (.unknown, source)
        }
        var request = ModelRequest(prompt: text, about: about?.value, wants: wants, tools: tools, turns: turns, mustAnswer: mustAnswer, conversation: conversation)
        if var need = history.excess[id] {
            Fit.cutResults(&request, &need)
            Fit.dropKnown(&request, &need)
            if let result = recap(&request, &need, &source, role, id, line) { return (result, source) }
            Fit.dropFacts(&request, &need)
            if need > 0 {
                return (.failed(Failure(line: line, problem: "This is too long for the .\(role.rawValue) model\(rules.holds[role].map { ", which takes \($0) tokens" } ?? "")", fix: about == nil ? "Shorten the prompt" : "Give it less to read, add `long: .inPieces` to the `ask`, or use a larger model")), source)
            }
        }
        let fingerprint = Fingerprint(of: request)
        switch history.reply(at: id, to: fingerprint) {
        case .replied(let reply, let event):
            source.from = [event]
            return (.known(reply, source), source)
        case .failed(let why): return (.failed(Failure(line: line, problem: why)), source)
        case nil: break
        }
        if let reach = rules.models[role], !reach.isSubset(of: source.limit) {
            return (.failed(Privacy.blocked("the .\(role.rawValue) model", reach, source.limit, line)), source)
        }
        pending.append(.reply(request, by: role, step: id, line: line, madeFrom: source.from.sorted()))
        return (.unknown, source)
    }

    /// The next thing to say in a chat. It works as `pursue` does, and also sees what was said before.
    private mutating func reply(
        _ instructions: Tracked, _ message: Tracked, _ knowing: Tracked?, _ tools: [Contract], _ limit: Int, _ role: Role, _ id: String, _ line: Int
    ) -> Outcome {
        var source = instructions
        var past: [Said] = []
        // What may not go where this model is stays out of the conversation it sees.
        let reach = rules.models[role] ?? .nowhere
        var recap: [String] = []
        for one in run.chat?.recaps ?? [] where reach.isSubset(of: one.limit) {
            recap += one.facts
            if one.outside == true { source.outside = true }
            source.limit.formIntersection(one.limit)
        }
        for line in run.chat?.past ?? [] {
            if reach.isSubset(of: line.limit) {
                past.append(line.said)
                source.limit.formIntersection(line.limit)
                if line.outside == true { source.outside = true }
            } else if past.last != Conversation.hidden {
                past.append(Conversation.hidden)
            }
        }
        if let knowing {
            source.absorb(knowing)
            guard knowing.value != nil else {
                if pending.isEmpty { isPartial = true }
                return .unknown
            }
        }
        let conversation = Conversation(past: past, recap: recap.isEmpty ? nil : recap, knowing: knowing?.value, startedAt: run.startedAt)
        return pursue(source, message, .text, tools, limit, role, id, line, conversation)
    }

    /// Puts facts in place of the older messages. Returns what to do instead while those aren't known.
    private mutating func recap(_ request: inout ModelRequest, _ need: inout Int, _ source: inout Tracked, _ role: Role, _ id: String, _ line: Int) -> Replied? {
        guard need > 0, let conversation = request.conversation, conversation.past.count > 1 else { return nil }
        let (old, new) = Fit.split(conversation.past, saving: need)
        // The quick model does this, unless it may not see what was said.
        let writer = rules.models[.small].map { $0.isSubset(of: source.limit) } == true ? Role.small : role
        let most = max(300, (rules.holds[writer] ?? 32000) / 2)
        var facts = conversation.recap ?? []
        let before = Fit.tokens(Fit.written(old)) + old.count * 6
        for (index, piece) in Fit.pieces(Fit.written(old), of: most).enumerated() {
            let step = "\(id)~recap\(index)"
            switch ask(source.with(.string(Recap.prompt)), source.with(.string(piece)), .list(.text), writer, nil, step, line) {
            case .known(let value):
                source.absorb(value)
                if case .list(let more)? = value.value { facts = Recap.joined(facts, more.map(\.text)) }
            case .unknown, .blocked: return .unknown
            // Better an answer without the older messages than none.
            case .failed: facts.append("An earlier part of the conversation can't be shown.")
            }
        }
        func size(_ facts: [String]) -> Int { facts.map { Fit.tokens($0) + 2 }.reduce(0, +) }
        need -= before - size(facts) + size(conversation.recap ?? [])
        request.conversation?.past = new
        request.conversation?.recap = facts
        return nil
    }

    private mutating func ask(_ prompt: Tracked, _ about: Tracked?, _ wants: Shape, _ role: Role, _ long: Long?, _ id: String, _ line: Int) -> Outcome {
        guard long == .inPieces, history.excess[id] != nil, let about, let material = about.value, let task = prompt.value?.text else {
            return reply(prompt, about, wants, [], [], false, role, id, line).0.map(\.answer)
        }
        let size: Int
        if let holds = rules.holds[role] {
            size = max(200, (holds - Fit.room(holds) - Fit.tokens(task) - Fit.tokens(wants.schema.json) - Fit.tokens(Wording.system)) * 2 / 3)
        } else {
            // The service said how much of this was too much.
            size = max(200, (Fit.tokens(material.text) - (history.excess[id] ?? 0)) * 2 / 3)
        }
        let pieces = Fit.pieces(material.text, of: size)
        var isList = false
        if case .list = wants { isList = true }
        var found: [Value]? = []
        var all = about
        for (index, piece) in pieces.enumerated() {
            let where_ = "This is part \(index + 1) of \(pieces.count) of something longer."
            let text = isList ? "\(task)\n\n\(where_)" : "\(where_) Write down everything in this part that matters for this task, with names, numbers and dates. If nothing does, write \"Nothing\". The task: \(task)"
            switch reply(prompt.with(.string(text)), about.with(.string(piece)), isList ? wants : .text, [], [], false, role, "\(id)~\(index)", line).0.map(\.answer) {
            case .known(let value):
                all.absorb(value)
                if case .list(let items)? = value.value { found? += items } else if let one = value.value { found?.append(one) }
            case .unknown: found = nil
            case .failed(let failure): return .failed(failure)
            case .blocked: return .blocked
            }
        }
        guard let found else { return .unknown }
        if isList { return .known(all.with(.list(found))) }
        // The notes can be too long again. They are shorter every time, or this gives up.
        let notes = found.map(\.text).joined(separator: "\n\n")
        let isShorter = Fit.tokens(notes) < Fit.tokens(material.text) * 3 / 4
        return ask(prompt, all.with(.string(notes)), wants, role, isShorter ? .inPieces : nil, "\(id)~all", line)
    }

    private mutating func pursue(
        _ goal: Tracked, _ about: Tracked?, _ wants: Shape, _ tools: [Contract], _ limit: Int, _ role: Role, _ id: String, _ line: Int,
        _ conversation: Conversation? = nil
    ) -> Outcome {
        var goal = goal
        var turns: [ModelRequest.Turn] = []
        for turn in 0 ..< max(1, limit) {
            let last = turn == max(1, limit) - 1
            let (replied, source) = reply(goal, about, wants, tools, turns, last, role, "\(id)#\(turn)", line, conversation)
            guard case .known(let reply, _) = replied else { return replied.map { _ in nil } }
            goal.absorb(source)
            guard case .calls(let calls) = reply.content else { return .known(source.with(reply.answer)) }
            if last { return .failed(Failure(line: line, problem: "The goal wasn't met in \(limit) replies", fix: "Raise `atMost`, or split the goal")) }

            var results: [ModelRequest.Result] = []
            var isWaiting = false
            for (index, call) in calls.enumerated() {
                func answer(_ text: String, error: Bool) { results.append(.init(id: call.id, text: text, isError: error)) }
                if call.tool == Fit.open.name {
                    answer(Fit.opened(call.input.text, in: turns) ?? "There is no result with this number.", error: false)
                    continue
                }
                guard let contract = tools.first(where: { $0.name == call.tool }) else {
                    answer("There is no tool called \(call.tool).", error: true)
                    continue
                }
                if let problem = contract.takes.mismatch(call.input) {
                    answer("Wrong input: \(problem).", error: true)
                    continue
                }
                switch use(contract, source.with(call.input), "\(id)#\(turn).\(index)", line) {
                case .known(let value):
                    goal.absorb(value)
                    // A held change has no result yet, and the model must not be told that it was made.
                    if held.isEmpty || !held.contains(where: { $0.step == "\(id)#\(turn).\(index)" }) {
                        answer(contract.gives == .nothing ? "Done." : value.value?.json ?? "", error: false)
                    } else {
                        isWaiting = true
                    }
                case .failed(let failure):
                    saidNo = false
                    answer(failure.problem, error: true)
                case .unknown: isWaiting = true
                case .blocked: return .blocked
                }
            }
            if isWaiting {
                isPartial = true
                return .unknown
            }
            turns.append(.init(reply: reply, results: results))
        }
        return .blocked
    }

    // MARK: Tools

    private mutating func use(_ contract: Contract, _ input: Tracked, _ id: String, _ line: Int) -> Outcome {
        var source = input
        source.absorb(reason)
        let isOnce = rules.isOnce(contract)
        guard let value = input.value else {
            if pending.isEmpty { isPartial = true }
            // What this change would be isn't known, so nothing after it can be promised either.
            return isOnce && pending.isEmpty ? .blocked : .unknown
        }
        let leaves = !contract.sends.isSubset(of: source.limit)
        let call = Call(step: id, line: line, contract: contract, input: value, leaves: leaves, madeFrom: source.from.sorted(), limit: source.limit, outside: source.outside)
        var result = Tracked(value: nil, from: source.from, limit: source.limit.intersection(contract.resultMayReach ?? rules.mayReach), outside: source.outside || contract.outside == true)

        if leaves, !rules.needsYes(contract) { return .failed(Privacy.blocked(contract.name, contract.sends, source.limit, line)) }
        if isOnce { return change(call, contract, &result) }
        switch history.read(call, changesMade: contract.does == .calculates ? nil : changesMade) {
        case .returned(let value, let event, let limit):
            result.value = value
            result.from = [event]
            if let limit { result.limit.formIntersection(limit) }
            return .known(result)
        case .failed(let why): return .failed(Failure(line: line, problem: "\(contract.name) failed: \(why)"))
        case nil:
            pending.append(.read(call))
            return .unknown
        }
    }

    private mutating func change(_ call: Call, _ contract: Contract, _ result: inout Tracked) -> Outcome {
        switch history.change(call) {
        case .returned(let value, let event):
            changesMade += 1
            result.value = value
            result.from = [event]
            return .known(result)
        case .failed(let why): return .failed(Failure(line: call.line, problem: "\(contract.name) failed: \(why)"))
        case .cutOff:
            guard pending.isEmpty, held.isEmpty else { return .blocked }
            if contract.afterCrash == .sendAgain {
                guard history.tries(call) < 4 else { return .failed(Failure(line: call.line, problem: "\(contract.name) was tried 4 times, and never said how it ended")) }
                pending = [.change(call)]
                return .blocked
            }
            if rules.canSettle.contains(contract.name) { pending = [.settle(call)] } else { cutOff = call }
            return .blocked
        case .declined:
            saidNo = true
            return .failed(Failure(line: call.line, problem: "\(asked(about: contract.name) == run.person ? "The person" : "The one who decides about this") said no to \(contract.name)", no: true))
        case nil: break
        }
        // Nothing that others wrote is remembered without a yes.
        let needsYes = rules.needsYes(contract) || contract.memory?.kind == .remember && call.outside == true
        guard pending.isEmpty else {
            // Look ahead for one complete question, unless this one was answered and is about to run.
            return needsYes && !history.wasApproved(step: call.step) ? .unknown : .blocked
        }
        if held.isEmpty, !needsYes || history.isApproved(call) {
            pending = [.change(call)]
            return .blocked
        }
        held.append(call)
        if contract.gives == .nothing {
            result.value = .null
            return .known(result)
        }
        return .unknown
    }
}

enum Privacy {
    static func blocked(_ what: String, _ reach: Reach, _ limit: Reach, _ line: Int) -> Failure {
        Failure(
            line: line,
            problem: "\(what) sends this to \(reach), and it may go \(limit == .nowhere ? "nowhere" : "only to \(limit)")",
            fix: "Create the World with `mayReach:` that includes it, use a model on this device, or let a person approve the tool")
    }
}

extension ModelReply {
    var answer: Value? { if case .answer(let value) = content { value } else { nil } }
}

extension Step {
    var line: Int {
        switch self {
        case .set, .finish: 0
        case .call(_, _, _, let line), .ask(_, _, _, _, _, _, let line), .pursue(_, _, _, _, _, _, _, let line), .reply(_, _, _, _, _, _, _, let line), .pause(_, _, let line), .when(_, _, _, let line),
             .choose(_, _, _, let line), .each(_, _, _, let line), .collect(_, _, _, _, let line), .improve(_, _, _, _, _, let line), .attempt(_, _, _, let line), .require(_, _, let line): line
        }
    }

    /// Whether a model answers a chat in here.
    var replies: Bool {
        switch self {
        case .reply: true
        case .when(_, let then, let otherwise, _): (then + otherwise).contains(where: \.replies)
        case .choose(_, let cases, let otherwise, _): (cases.flatMap(\.steps) + (otherwise ?? [])).contains(where: \.replies)
        case .each(_, _, let steps, _), .collect(_, _, let steps, _, _), .improve(_, _, _, let steps, _, _): steps.contains(where: \.replies)
        case .attempt(let steps, let otherwise, _, _): (steps + otherwise).contains(where: \.replies)
        case .set, .call, .ask, .pursue, .pause, .require, .finish: false
        }
    }

    /// Whether this step can end the steps around it, so that reaching the next one says something.
    var canLeave: Bool {
        switch self {
        case .finish, .require: true
        case .when(_, let then, let otherwise, _): (then + otherwise).contains(where: \.canLeave)
        case .choose(_, let cases, let otherwise, _): (cases.flatMap(\.steps) + (otherwise ?? [])).contains(where: \.canLeave)
        case .each(_, _, let steps, _): steps.contains(where: \.canLeave)
        case .set, .call, .ask, .pursue, .reply, .pause, .collect, .improve, .attempt: false
        }
    }
}
