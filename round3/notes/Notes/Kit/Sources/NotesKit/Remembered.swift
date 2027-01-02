import Foundation
import Swarm

/// The assistant's one World. Every model in it is this one, and it has to be on this device.
///
/// Swarm refuses a cloud model for the answer by itself. It wouldn't say anything about one that only looks for facts
/// to remember, so this looks at the model first.
public func notesWorld(_ name: String = "phone", model: any Model, store: any RunStore, notes: Notebook) throws -> World {
    guard model.reach == .nowhere else {
        throw Failure(problem: "This model would send notes to \(model.reach)", fix: "Use a model on this device")
    }
    return World(name, models: [.small: model, .standard: model], mayReach: .nowhere, store: store)
        .providing(searchNotes) { text in await notes.search(text) }
        .providing(readNote) { id in await notes.read(id) }
        .learning(preferences)
}

/// Where a preference was said, kept after it was corrected or replaced, so that deleting it finds all of it.
@Generable struct Told: Hashable {
    var topic: String
    var chat: String
    var lines: [Int]
    /// Everything it ever said.
    var wishes: [String]
}

private let told = Memory<Told>("told", "Where preferences were said.", oneFor: \.topic)

/// An answer is still being made from what should be deleted.
public struct AnswerIsOpen: Error, CustomStringConvertible {
    public var description: String { "An answer isn't finished yet. Wait for it, or delete this together with the chat." }
}

/// Shows, corrects and deletes what is remembered.
///
/// `World.forget` clears the lines a fact was learned from, and those with the same words. An answer can tell a fact in
/// other words, and a corrected fact no longer knows where it was said. This takes care of both.
struct Remembered {
    let world: World
    private typealias Store = RunStore & FactStore & ChatStore

    private var store: any Store {
        get throws {
            guard let store = world.store as? any Store else { throw Failure(problem: "This store can't keep chats and facts", fix: "Use FileStore") }
            return store
        }
    }

    func all() async throws -> [Preference] { try await world.remembered(preferences) }

    /// Puts a corrected preference in place of the old one. The chat stays as it was.
    func correct(_ old: Preference, to new: Preference) async throws {
        let topics = [Self.key(old.topic), Self.key(new.topic)]
        let known = try await history().filter { topics.contains(Self.key($0.topic)) }
        // First of all note what there is to delete, should this be cut off.
        let chat = known.first { Self.key($0.topic) == topics[0] }?.chat ?? known.first?.chat ?? ""
        try await world.remember(told, Told(
            topic: new.topic, chat: chat, lines: Set(known.flatMap(\.lines)).sorted(), wishes: Set(known.flatMap(\.wishes) + [old.wish, new.wish]).sorted()))
        try await world.remember(preferences, new)
        if topics[0] != topics[1] { try await drop(topics[0]) }
    }

    /// Deletes a preference and everything it left: where it was said, answers that repeat it, and the saved work on
    /// answers. Notes and the rest of the chat stay.
    func forget(_ old: Preference) async throws {
        let store = try store, key = Self.key(old.topic)
        let runs = try await self.runs()
        if runs.contains(where: { $0.chat?.number != 0 && $0.status != .done && $0.status != .failed }) { throw AnswerIsOpen() }
        let history = try await history()
        let mine = history.first { Self.key($0.topic) == key }
        // The runs are about to go, and they know where the others were said.
        for other in try await remaining(history) where Self.key(other.topic) != key { try await world.remember(told, other) }
        for chat in try await store.belongings(of: .owner).chats {
            let lines = try await store.lines(of: chat, after: 0, limit: .max)
            let holding = Self.holding(lines, mine?.chat == chat ? mine?.lines ?? [] : [], wishes: [old.wish] + (mine?.wishes ?? []))
            // Also when there are none: this drops the short version of the chat that Swarm keeps.
            try await store.rewrite(holding.map { try $0.emptied() }, of: chat)
        }
        for run in runs { try await store.remove(run.id) }
        try await drop(key, from: [told.__definition.name])
        // Last, so that it is still in the list if this was cut off.
        try await world.forget(preferences, old)
    }

    /// Deletes the chat and the work on its answers. What is remembered stays.
    func clearChat() async throws {
        let store = try store
        // Lines have new numbers in a new chat.
        for fact in try await store.facts(of: .owner) where fact.memory == told.__definition.name { try await store.remove(fact) }
        for chat in try await store.belongings(of: .owner).chats { try await store.removeChat(chat) }
        for run in try await runs() { try await store.remove(run.id) }
    }

    /// Deletes everything but the notes.
    func forgetEverything() async throws {
        try await world.forget(.owner)
        try await clearChat()
    }

    /// For when the app starts: finishes what was cut off, and deletes saved work that is a month old.
    func tidyUp(now: Date = Date()) async throws {
        let store = try store, chats = try await store.belongings(of: .owner).chats
        for run in try await runs() where run.chat.map({ !chats.contains($0.chat) }) == true { try await store.remove(run.id) }
        for one in try await remaining(history()) { try await world.remember(told, one) }
        try await world.clearRuns(endedBefore: now.addingTimeInterval(-30 * 86400))
        // Nothing has this name. Swarm then finishes what it was forgetting.
        try await world.forget(preferences, Preference(topic: "", wish: ""))
    }

    // MARK: Where it was said

    private static func key(_ topic: String) -> String { topic.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }

    private func runs() async throws -> [SavedRun] {
        let store = try store
        var found: [SavedRun] = []
        for id in try await store.belongings(of: .owner).runs { if let run = try await store.load(id) { found.append(run) } }
        return found
    }

    /// Where each preference was said, and what it ever was, by topic.
    private func history() async throws -> [Told] {
        var all: [String: Told] = [:]
        func add(_ topic: String, _ chat: String, _ lines: [Int], _ wishes: [String]) {
            let old = all[Self.key(topic)]
            all[Self.key(topic)] = Told(
                topic: topic, chat: chat.isEmpty ? old?.chat ?? "" : chat,
                lines: Set((old?.lines ?? []) + lines).sorted(), wishes: Set((old?.wishes ?? []) + wishes).sorted())
        }
        for one in try await world.remembered(told) { add(one.topic, one.chat, one.lines, one.wishes) }
        let chats = try await store.belongings(of: .owner).chats
        for fact in try await store.facts(of: .owner) where fact.memory == preferences.__definition.name {
            let value: Preference = try fact.value.decoded()
            // A chat that was cleared has no lines any more.
            let chat = fact.chat.flatMap { chats.contains($0) ? $0 : nil }
            add(value.topic, chat ?? "", chat == nil ? [] : fact.lines, [value.wish])
        }
        // A fact that was replaced is only left in the run that learned it.
        for run in try await runs() {
            for event in run.events {
                guard case .returned(_, let call, _) = event.fact, call.memory?.kind == .remember, call.memory?.memory == preferences.__definition.name else { continue }
                let value: Preference = try call.input.decoded()
                add(value.topic, run.chat?.chat ?? "", run.chat?.lines ?? [], [value.wish])
            }
        }
        return Array(all.values)
    }

    /// Without topics that are gone, such as one that was corrected into another.
    private func remaining(_ history: [Told]) async throws -> [Told] {
        let topics = try await Set(all().map { Self.key($0.topic) })
        return history.filter { topics.contains(Self.key($0.topic)) }
    }

    private func drop(_ topic: String, from memories: [String] = [preferences.__definition.name, told.__definition.name]) async throws {
        let store = try store
        for fact in try await store.facts(of: .owner) where memories.contains(fact.memory) && fact.key == topic { try await store.remove(fact) }
    }

    /// The lines it was said in, the answers to those, and every line that shares a word with it.
    static func holding(_ lines: [ChatLine], _ sources: [Int], wishes: [String]) -> [ChatLine] {
        let words = Words.of(wishes.joined(separator: " "))
        var turns: Set<Int> = []
        for source in sources {
            for line in lines { if case .began(let turn, let covers, _) = line.fact, covers >= source { turns.insert(turn); break } }
        }
        return lines.filter { line in
            switch line.fact {
            case .person(let message): sources.contains(line.number) || Words.shared(words, Words.of(message.text)) > 0
            case .agent(let text, _): line.turn.map(turns.contains) == true || Words.shared(words, Words.of(text)) > 0
            case .failed(let failure, _): Words.shared(words, Words.of(failure.description)) > 0
            default: false
            }
        }
    }
}

extension ChatLine {
    /// The same line without what it said. Swarm has no public way to write one, so this goes through its saved form.
    fileprivate func emptied() throws -> ChatLine {
        guard case .record(var fields) = try Value(encoding: self) else { throw Failure(problem: "A chat line can't be cleared") }
        fields["fact"] = ["forgotten": [:]]
        fields["outside"] = nil
        return try Value.record(fields).decoded()
    }
}
