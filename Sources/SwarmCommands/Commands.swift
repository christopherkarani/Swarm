import Foundation
import Swarm
import SwarmTesting

/// The `check`, `run`, `why`, `replay` and `mcp` commands for your agents.
///
/// Give your package an executable with this as its `main.swift`:
///
/// ```swift
/// import SwarmCommands
/// await Commands(server, agents: [schoolLetter]).main()
/// ```
///
/// Everything prints JSON. The exit code is 0 when it worked and 1 when something needs fixing.
public struct Commands: Sendable {
    let world: World
    let agents: [any AnyAgent]
    /// Where `run --scripted` keeps its runs.
    let folder: URL
    /// Where `check` looks for App Intents.
    let sources: URL

    public init(_ world: World, agents: [any AnyAgent], folder: URL = URL(fileURLWithPath: ".swarm/runs"), sources: URL = URL(fileURLWithPath: ".")) {
        self.sources = sources
        self.world = world
        self.agents = agents
        self.folder = folder
    }

    public func main(_ arguments: [String] = Array(CommandLine.arguments.dropFirst())) async -> Never {
        if arguments.first == "mcp" { await serve() }
        if arguments.first == "chat", let (name, id, person) = open(arguments) { await talk(name, id, person) }
        let (output, worked) = await perform(arguments)
        // Swift code is printed as it is.
        if case .string(let text) = output { print(text) } else { print(Commands.pretty(output)) }
        exit(worked ? 0 : 1)
    }

    static let help: Value = [
        "agents": "List the agents, with what they take and give",
        "check [agent]": "Find everything that would stop an agent from working here, and say what it can do",
        "intents [file] [--world name]": "App Intents and App Shortcuts for these agents, as Swift. With a file it writes them there, unless the file exists. --world is the app's World, which is called `world` if you don't say",
        "siri [file]": "Makes every agent a tool that Siri chooses by itself, without a set phrase. For the whole app at once, from iOS 27.3",
        "siri --requests [file] --app <name> --bundle <id>": "A UI test that says things to the real Siri and counts how often it chooses the right agent",
        "run <agent> <input JSON> [--person id] [--yes]": "Run it for real. --yes approves everything it asks",
        "run <agent> <input JSON> --scripted <file>": "Run it with written replies and tool results. Touches nothing real and needs no key",
        "chat <agent> [message] [--chat id] [--person id]": "Talk to an agent that takes a Message. With a message it prints what came back as JSON. Without one it opens the chat here. The same --chat id goes on with that chat",
        "chats <id>": "Everything said in a chat, with the run behind each answer",
        "show <run>": "Everything that happened in a run",
        "why <run> [event or tool]": "What led to an event, or to each use of a tool. Without one, to the end of the run",
        "questions [--person id]": "What a person is being asked",
        "answer <question> yes|no [--person id] [--only-save]": "Answer a question and carry on here. With --only-save, a server's Worker carries on",
        "facts [--person id]": "What is remembered about a person",
        "forget [--person id] --yes": "Delete every fact, chat and run of a person",
        "unfinished": "Runs that were cut off or paused, and can be carried on now. A run shows up here 30 seconds after it was cut off",
        "resume <run>": "Carry on with a run that was cut off or paused",
        "retry <run>": "Try a failed run again from the step that failed",
        "replay <run> [agent]": "What the agent, as it is written now, would have done in that run",
        "mcp": "Offer check, run --scripted, show, why and replay to a coding agent over MCP",
        "scripted file": ["replies": ["one JSON value for each model reply, in order", ["use": [["tool": "find_clash", "input": "Tue"]]]], "tools": ["find_clash": ["one result for each use, and the last one repeats"]]],
    ]

    /// Writes a file, or returns the text when there is none. It never writes over one.
    private func give(_ text: String, _ words: [String], _ next: String) throws -> Value {
        guard words.count > 1 else { return .string(text) }
        let file = URL(fileURLWithPath: words[1])
        if FileManager.default.fileExists(atPath: file.path) {
            throw Failure(problem: "\(words[1]) already exists, and may hold your own changes", fix: "Run `\(words[0])` without a file, and take over what you need")
        }
        try Data(text.utf8).write(to: file)
        return ["wrote": .string(words[1]), "next": .string(next)]
    }

    /// Runs one command and returns what it prints, and whether it worked.
    public func perform(_ arguments: [String]) async -> (Value, Bool) {
        do {
            var words = arguments
            func option(_ name: String) throws -> String? {
                guard let index = words.firstIndex(of: name) else { return nil }
                guard words.indices.contains(index + 1) else { throw Failure(problem: "\(name) needs a value") }
                defer { words.removeSubrange(index ... index + 1) }
                return words[index + 1]
            }
            func flag(_ name: String) -> Bool {
                guard let index = words.firstIndex(of: name) else { return false }
                words.remove(at: index)
                return true
            }
            let person = try option("--person").map { Person($0) } ?? .owner
            let script = try option("--scripted")
            let yes = flag("--yes")
            let chat = try option("--chat")
            func word(_ index: Int, _ what: String) throws -> String {
                guard words.indices.contains(index) else { throw Failure(problem: "`\(words.first ?? "")` needs \(what)", fix: "Run `help` to see how it is used") }
                return words[index]
            }

            switch words.first ?? "help" {
            case "help", "--help", "-h": return (Commands.help, true)
            case "agents": return (.list(agents.map(describe)), true)
            case "check":
                let chosen = words.count > 1 ? try [find(words[1])] : agents
                let all = agents.map(\.blueprint)
                let drift = Intents.problems(all, in: sources).merging(SiriTools.problems(all, in: sources), uniquingKeysWith: +)
                let reports = chosen.map { check($0, drift[$0.blueprint.name] ?? []) }
                return (.list(reports), reports.allSatisfy { $0["problems"] == [] })
            case "intents":
                let world = try option("--world") ?? "world"
                let text = try Intents.write(agents.map(\.blueprint), world: world)
                return try (give(text, words, "Add the file to the app target. The app needs a `let \(world): World`"), true)
            case "siri":
                let app = try option("--app"), bundle = try option("--bundle"), all = agents.map(\.blueprint)
                guard flag("--requests") else { return try (give(SiriTools.write(all.map(\.name)), words, "Add the file to the app target, run `check`, and measure with `siri --requests`"), true) }
                guard let app, let bundle else { throw Failure(problem: "`siri --requests` needs the app", fix: "Add --app <the name people say> --bundle <its bundle identifier>") }
                return try (give(SiriTools.requests(all.map(\.name), app: app, bundle: bundle), words, "Add the file to a UI test target, write at least 20 requests, and run it on a real iPhone"), true)
            case "run":
                let agent = try find(word(1, "an agent"))
                let input = try parse(word(2, "an input as JSON"), agent.blueprint.takes)
                if let script {
                    let text = try script.hasPrefix("{") ? Data(script.utf8) : Data(contentsOf: URL(fileURLWithPath: script))
                    return try await report(rehearse(agent, input, JSONDecoder().decode(Script.self, from: text), person))
                }
                return try await report(finish(world.create(agent.blueprint, input, for: person), in: world, person, yes))
            case "chat":
                let agent = try chatting(word(1, "an agent"))
                let id = chat ?? "terminal-\(UUID().uuidString.prefix(8).lowercased())"
                return try await say(words.dropFirst(2).joined(separator: " "), world.chat(id, with: agent, for: person))
            case "chats": return try await (.list(world.chats.lines(of: word(1, "a chat id"), after: 0, limit: 10000).map(line)), true)
            case "show": return try await (show(load(word(1, "a run id"))), true)
            case "why": return try await (why(load(word(1, "a run id")), words.count > 2 ? words[2] : nil), true)
            case "questions": return try await (Value(encoding: world.questions(for: person)), true)
            case "answer":
                let onlySave = flag("--only-save")
                let question = try word(1, "a question id"), answer = try word(2, "yes or no")
                guard let answer = Answer(rawValue: answer) else { throw Failure(problem: "The answer is yes or no") }
                switch try await world.answer(question, answer, by: person) {
                case .accepted where onlySave: return ("Saved", true)
                case .accepted: return try await report(finish(String(question.prefix { $0 != "." }), in: world, person, false))
                case .stale: throw Failure(problem: "This question was already answered, or has changed", fix: "Run `questions` to see what is open")
                case .notAllowed: throw Failure(problem: "\(person) may not answer this", fix: "Add --person with the person who was asked. `show` says who that is")
                }
            case "facts": return try await (.list(world.facts.facts(of: person).filter { $0.forgottenAt == nil }.map { ["memory": .string($0.memory), "fact": $0.value] }), true)
            case "forget":
                guard yes else { throw Failure(problem: "This deletes every fact, chat and run of \(person), for good", fix: "Add --yes if the person wants that") }
                try await world.forget(person)
                return (.string("Everything about \(person) is gone"), true)
            case "unfinished": return try await (.list(world.store.ready(limit: 100).map(Value.string)), true)
            case "resume": return try await report(world.drive(word(1, "a run id")))
            case "retry":
                let run = try await world.retry(Run<Nothing>(load(word(1, "a run id"))))
                return report(run.saved)
            case "replay":
                let run = try await load(word(1, "a run id"))
                let agent = try find(words.count > 2 ? words[2] : run.agent.name)
                return try (Value(encoding: world.replay(run, with: agent)), true)
            default: throw Failure(problem: "There is no command called \(words[0])", fix: "Run `help`")
            }
        } catch let error as Problems {
            return (["problems": (try? Value(encoding: error.problems)) ?? []], false)
        } catch let error as Failure {
            return (["problem": .string(error.problem), "fix": .string(error.fix)], false)
        } catch {
            return (["problem": .string("\(error)")], false)
        }
    }

    // MARK: Agents

    private func find(_ name: String) throws -> any AnyAgent {
        guard let agent = agents.first(where: { $0.blueprint.name == name }) else {
            throw Failure(problem: "There is no agent called \(name)", fix: "Use one of \(agents.map(\.blueprint.name).joined(separator: ", ")), or add it to Commands(…, agents:)")
        }
        return agent
    }

    private func describe(_ agent: any AnyAgent) -> Value {
        let blueprint = agent.blueprint
        return [
            "agent": .string(blueprint.name), "about": .string(blueprint.about), "file": .string(blueprint.file),
            "takes": .string(blueprint.takes.name), "input": blueprint.takes.schema, "gives": .string(blueprint.gives.name),
        ]
    }

    private func check(_ agent: any AnyAgent, _ more: [Problem]) -> Value {
        let facts = world.facts(agent)
        return [
            "agent": .string(agent.blueprint.name),
            "file": .string(agent.blueprint.file),
            "problems": (try? Value(encoding: world.check(agent) + more)) ?? [],
            "changes": .list(facts.changes.sorted().map(Value.string)),
            "reads": .list(facts.reads.sorted().map(Value.string)),
            "own functions": .list(facts.calculates.sorted().map(Value.string)),
            "sends": .list(facts.leaves.map { ["line": .int($0.line), "by": .string($0.by), "to": .string($0.to.description), "after a yes": .bool($0.afterYes)] }),
            "fixed prompt tokens": .int(facts.fixedTokens),
            "model replies": .string("\(facts.fewestReplies) to \(facts.mostReplies.map(String.init) ?? "as many as its lists need")"),
        ]
    }

    /// Accepts bare text for an agent that takes a `String`.
    private func parse(_ text: String, _ shape: Shape) throws -> Value {
        if let value = try? JSONDecoder().decode(Value.self, from: Data(text.utf8)), shape.mismatch(value) == nil { return value }
        if shape == .text { return .string(text) }
        let value = try? JSONDecoder().decode(Value.self, from: Data(text.utf8))
        throw Failure(problem: value.flatMap { shape.mismatch($0) } ?? "The input isn't JSON: \(text.prefix(60))", fix: "It has to match \(shape.schema.json)")
    }

    // MARK: Runs

    private struct Script: Decodable {
        var replies: [Value]?
        var tools: [String: [Value]]?
    }

    private actor Results {
        var tools: [String: [Value]]
        init(_ tools: [String: [Value]]) { self.tools = tools }
        func next(_ tool: String) -> Value? {
            guard let values = tools[tool], let first = values.first else { return nil }
            if values.count > 1 { tools[tool] = Array(values.dropFirst()) }
            return first
        }
    }

    private func rehearse(_ agent: any AnyAgent, _ input: Value, _ script: Script, _ person: Person) async throws -> SavedRun {
        let model = Scripted((script.replies ?? []).map { reply in
            guard case .list(let uses)? = reply["use"] else { return .value(reply) }
            return .use(uses.map { (tool: $0["tool"]?.text ?? "", input: $0["input"] ?? .null) })
        }, reach: world.modelReach)
        let results = Results(script.tools ?? [:])
        let store = try FileStore(folder)
        let scripted = world.scripted(model, store: store, agent: agent) { contract in
            if let value = await results.next(contract.name) { return value }
            if contract.gives == .nothing || contract.gives.isOptional { return .null }
            throw Failure(problem: "The script has no result for \(contract.name)", fix: "Add it under \"tools\": {\"\(contract.name)\": [\(contract.gives.name)]}")
        }
        return try await finish(scripted.create(agent.blueprint, input, for: person), in: scripted, person, true)
    }

    private func finish(_ id: String, in world: World, _ person: Person, _ yes: Bool) async throws -> SavedRun {
        var run = try await world.drive(id)
        while yes, let question = run.question {
            guard try await world.answer(question.id, .yes, by: person) == .accepted else { break }
            run = try await world.drive(id)
        }
        return run
    }

    private func load(_ id: String) async throws -> SavedRun {
        if let run = try await world.store.load(id) { return run }
        if let run = try await FileStore(folder).load(id) { return run }
        let place = (world.store as? FileStore).map { $0.folder.path } ?? "\(world.name)'s store"
        throw Failure(problem: "There is no run called \(id) in \(place) or \(folder.path)", fix: "Check the store that main.swift gives the World")
    }

    private func report(_ run: SavedRun) -> (Value, Bool) {
        var fields: [String: Value] = ["run": .string(run.id), "agent": .string(run.agent.name), "status": .string(run.status.rawValue)]
        let changes: [Value] = run.events.compactMap { event in
            guard case .returned(_, let call, true) = event.fact else { return nil }
            return ["event": .int(event.id), "line": .int(call.line), "tool": .string(call.tool), "input": call.input]
        }
        fields["changes made"] = .list(changes)
        switch run.events.last?.fact {
        case .finished(let value)?: fields["output"] = value
        case .ended(let failure)?:
            fields["line"] = .int(failure.line)
            fields["problem"] = .string(failure.problem)
            fields["fix"] = .string(failure.fix.isEmpty ? "Run `why \(run.id)` to see what led to this" : failure.fix)
        case .stopped(let why, _)?: fields["problem"] = .string(why)
        case .waiting(let question)?: fields["question"] = try? Value(encoding: question)
        default: break
        }
        return (.record(fields), run.status != .failed)
    }

    // MARK: Explaining

    private func show(_ run: SavedRun) -> Value {
        ["run": .string(run.id), "agent": .string(run.agent.name), "status": .string(run.status.rawValue), "events": .list(run.events.map { explain($0, run) })]
    }

    private func why(_ run: SavedRun, _ target: String?) throws -> Value {
        var ends = [run.events.count - 1]
        if let target {
            ends = Int(target).map { [$0] } ?? run.events.filter { if case .returned(_, let call, _) = $0.fact { call.tool == target } else { false } }.map(\.id)
        }
        guard !ends.isEmpty, ends.allSatisfy(run.events.indices.contains) else {
            throw Failure(problem: "Run \(run.id) has no event \(target ?? "")", fix: "Use 0 to \(run.events.count - 1), or the name of a tool it used")
        }
        var wanted = Set(ends), open = ends
        while let next = open.popLast() {
            var causes = run.events[next].madeFrom
            // A failure doesn't say what it came from, so show what happened just before it.
            if causes.isEmpty, ends.contains(next), next > 0 { causes = [next - 1] }
            for cause in causes where wanted.insert(cause).inserted { open.append(cause) }
        }
        return ["run": .string(run.id), "because": .list(wanted.sorted().map { explain(run.events[$0], run) })]
    }

    private func explain(_ event: Event, _ run: SavedRun) -> Value {
        var fields: [String: Value] = ["event": .int(event.id)]
        if event.line > 0 { fields["line"] = .int(event.line) }
        if !event.madeFrom.isEmpty { fields["made from"] = .list(event.madeFrom.map(Value.int)) }
        switch event.fact {
        case .started(let input): fields["started with"] = input
        case .replied(let reply, _):
            fields["model"] = .string(reply.model)
            fields["asked"] = .string(world.prompt(of: event, in: run) ?? "")
            switch reply.content {
            case .answer(let value): fields["answered"] = value
            case .calls(let calls): fields["chose"] = .list(calls.map { ["tool": .string($0.tool), "input": $0.input] })
            }
        case .tooLong(let by, _): fields["note"] = .string("The prompt was \(by) tokens too long, so a shorter one follows")
        case .began(let call): fields["began"] = .string(call.tool); fields["input"] = call.input
        case .returned(let value, let call, _): fields["tool"] = .string(call.tool); fields["input"] = call.input; fields["returned"] = value
        case .failed(let why, _): fields["failed"] = .string(why)
        case .didNotHappen: fields["note"] = "The change that was cut off had not been made"
        case .waiting(let question): fields["asked \(question.person)"] = .list(question.changes.map { ["tool": .string($0.tool), "input": $0.input, "line": .int($0.line)] })
        case .answered(let answer, _, let person): fields["\(person) said"] = .string(answer.rawValue)
        case .stopped(let why, _): fields["stopped"] = .string(why)
        case .sleeping(let until): fields["waits until"] = .string(until.formatted(.iso8601))
        case .woke: fields["note"] = "The wait was over"
        case .retried: fields["note"] = "Tried again"
        case .finished(let value): fields["output"] = value
        case .ended(let failure): fields["problem"] = .string(failure.problem); fields["fix"] = .string(failure.fix)
        }
        return .record(fields)
    }

    static func pretty(_ value: Value) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? value.json
    }
}
