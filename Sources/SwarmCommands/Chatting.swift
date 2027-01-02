import Foundation
import Swarm

extension Commands {
    func chatting(_ name: String) throws -> Agent<Message, String> {
        guard let agent = agents.first(where: { $0.blueprint.name == name }) else { throw Failure(problem: "There is no agent called \(name)", fix: "Run `agents` to see them") }
        guard let agent = agent as? Agent<Message, String> else { throw Failure(problem: "\(name) can't chat, because it takes \(agent.blueprint.takes.name) and gives \(agent.blueprint.gives.name)", fix: "A chat agent takes a Message and returns a String") }
        return agent
    }

    /// Says one thing and reports what came back.
    func say(_ text: String, _ chat: Chat) async throws -> (Value, Bool) {
        var fields: [String: Value] = ["chat": .string(chat.id)]
        do {
            for try await update in text.isEmpty ? chat.carryOn() : chat.send(text) {
                switch update {
                case .text: break
                case .question(let question): fields["question"] = try Value(encoding: question)
                case .done(let reply): fields["reply"] = .string(reply)
                case .paused(let why): fields["paused"] = .string(why)
                }
            }
        } catch let failure as Failure {
            fields["problem"] = .string(failure.problem)
            fields["fix"] = .string(failure.fix)
        } catch let limit as ChatLimit {
            fields["problem"] = .string(limit.description)
        }
        if let run = try await chat.lines().last(where: { $0.run != nil })?.run { fields["run"] = .string(run) }
        return (.record(fields), fields["problem"] == nil)
    }

    func line(_ line: ChatLine) -> Value {
        var fields: [String: Value] = ["line": .int(line.number), "at": .string(line.at.formatted(.iso8601))]
        if let run = line.run { fields["run"] = .string(run) }
        switch line.fact {
        case .person(let message): fields["person"] = .string(message.text)
        case .agent(let text, _): fields["agent"] = .string(text)
        case .began(let turn, let covers, _): fields["note"] = .string("Turn \(turn) answers everything up to line \(covers)")
        case .asked(let question): fields["asked \(question.person)"] = .list(question.changes.map { ["tool": .string($0.tool), "input": $0.input] })
        case .learned(let covers): fields["read for facts up to line"] = .int(covers)
        case .taken(let person): fields["taken over by"] = .string(person.id)
        case .heard(let text): fields["heard only"] = .string(text)
        case .givenBack: fields["given back to"] = "the agent"
        case .staff(let text): fields["written by a person"] = .string(text)
        case .holding(let chat): fields["answers"] = chat.map(Value.string) ?? .null
        case .forgotten: fields["forgotten"] = true
        case .recap(let facts, let covers, _): fields["facts up to line \(covers)"] = .list(facts.map(Value.string))
        case .later(let date, _): fields["waits until"] = .string(date.formatted(.iso8601))
        case .failed(let failure, _): fields["problem"] = .string(failure.description)
        }
        return .record(fields)
    }

    /// The agent, chat and person, if the command line has no message.
    func open(_ arguments: [String]) -> (String, String, Person)? {
        var words = Array(arguments.dropFirst()), id = "terminal", person = Person.owner
        for name in ["--chat", "--person"] {
            guard let index = words.firstIndex(of: name), words.indices.contains(index + 1) else { continue }
            if name == "--chat" { id = words[index + 1] } else { person = Person(words[index + 1]) }
            words.removeSubrange(index ... index + 1)
        }
        return words.count == 1 && isatty(0) == 1 ? (words[0], id, person) : nil
    }

    /// A chat in the terminal, for a person.
    func talk(_ name: String, _ id: String, _ person: Person) async -> Never {
        func write(_ text: String) { FileHandle.standardOutput.write(Data(text.utf8)) }
        do {
            let chat = try world.chat(id, with: chatting(name), for: person)
            write("Chatting with \(name). Press Control-D to stop.\n")
            try await show(chat.carryOn(), chat, write)
            write("> ")
            while let text = readLine() {
                if !text.isEmpty {
                    do { try await show(chat.send(text), chat, write) } catch { write("\(error)\n") }
                }
                write("> ")
            }
            write("\n")
            exit(0)
        } catch {
            write("\(error)\n")
            exit(1)
        }
    }

    private func show(_ updates: AsyncThrowingStream<Chat.Update, any Error>, _ chat: Chat, _ write: (String) -> Void) async throws {
        var shown = ""
        func grow(_ text: String) {
            if text.hasPrefix(shown) { write(String(text.dropFirst(shown.count))) } else { write("\n" + text) }
            shown = text
        }
        for try await update in updates {
            switch update {
            case .text(let text): grow(text)
            case .done(let text): grow(text); write("\n")
            case .paused(let why): write("(\(why))\n")
            case .question(let question):
                write("\(question.person) is asked:\n")
                for change in question.changes { write("  \(change.tool) \(change.input.json)\n") }
                write("yes or no? ")
                // Only the exact word counts.
                guard let answer = readLine().flatMap({ Answer(rawValue: $0.lowercased().trimmingCharacters(in: .whitespaces)) }) else {
                    write("Left open. Answer it with `answer \(question.id) yes`.\n")
                    return
                }
                return try await show(chat.answer(question, answer, by: question.person), chat, write)
            }
        }
    }
}
