import Foundation
import Swarm

/// The assistant on one phone: its model, its chat and what it remembers. All of it is in one folder.
public struct Assistant: Sendable {
    /// What is left after something was deleted.
    public enum Left: Sendable, Hashable {
        case nothing
        /// The chat still has these words in it. Clearing the chat takes them away.
        case wordsInChat
        /// A paused answer still uses it. It goes when that answer is finished, or when the chat is cleared.
        case openAnswer
    }

    public let world: World
    public let chat: Chat
    private let store: FileStore

    /// - Parameters:
    ///   - folder: Kept out of backups, so that nothing of it is ever anywhere else.
    ///   - model: Has to run on this device. Any other is refused.
    public init(in folder: URL, model: any Model, notes: NoteBook) throws {
        guard model.reach == .nowhere else {
            throw Failure(problem: "This model would send notes to \(model.reach)", fix: "Use a model on the device, such as OnDevice()")
        }
        var folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if canImport(Darwin)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        #endif
        store = try FileStore(folder)
        world = World("phone", models: [.small: model, .standard: model], mayReach: .nowhere, store: store)
            .providing(searchNotes) { try await notes.search($0) }
            .providing(latestNotes) { try await notes.latest() }
            .learning(preferences)
        chat = world.chat("notes", with: notesHelper)
    }

    // MARK: What it remembers

    /// Newest first.
    public func remembered() async throws -> [Preference] { try await world.remembered(preferences) }

    /// Puts a corrected wish in place of what was remembered.
    public func correct(_ old: Preference, to wish: String) async throws {
        let wish = wish.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wish.isEmpty else { throw Failure(problem: "Write how you like it, or delete it") }
        guard wish != old.wish else { return }
        try await world.remember(preferences, Preference(topic: old.topic, wish: wish))
    }

    /// Deletes one thing: the fact, where the person said it, the answers to that, and every saved run.
    ///
    /// - Parameter clearingChat: Also deletes the whole chat. Only then it can't be there in other words either.
    public func forget(_ fact: Preference, clearingChat: Bool) async throws -> Left {
        try await world.forget(preferences, fact)
        if clearingChat {
            try await clearChat()
            return .nothing
        }
        // Finished runs are only there to be looked at, and hold what was recalled for them.
        for run in try await runs() where run.status == .done || run.status == .failed { try await store.remove(run.id) }
        if try await isForgetting { return .openAnswer }
        // Swarm doesn't search for very short words, such as "tea".
        return try await chat.lines().contains { Self.words(of: $0).map { Self.holds($0, fact.wish) } ?? false } ? .wordsInChat : .nothing
    }

    /// Deletes everything that was said. What is remembered stays.
    public func clearChat() async throws {
        // The runs go first. A new chat counts its answers from 1 again, and must not find an old one.
        for run in try await store.belongings(of: .owner).runs { try await store.remove(run) }
        try await store.removeChat(chat.id)
        try await finishForgetting()
    }

    /// Deletes all of it: what is remembered, the chat and every run. The notes stay.
    public func forgetEverything() async throws {
        try await clearChat()
        try await world.forget(.owner)
    }

    // MARK: Around an answer

    /// Once when the app starts, before anything is asked: deletes what the last answers left, and finishes deleting what was cut off.
    public func tidyUp() async throws {
        let lines = try await chat.lines()
        let ended = Set(lines.compactMap(\.turn))
        let open = lines.compactMap { line -> String? in
            if case .began(let turn, _, let run) = line.fact, !ended.contains(turn) { run } else { nil }
        }
        for run in try await store.belongings(of: .owner).runs where !open.contains(run) { try await store.remove(run) }
        try await finishForgetting()
    }

    /// Waits until the person's messages were looked through for wishes. That happens after the answer is out.
    ///
    /// - Returns: False if that isn't done in time. Then it is done after the next answer.
    @discardableResult
    public func learns(within seconds: Double = 60) async throws -> Bool {
        let end = Date(timeIntervalSinceNow: seconds)
        while true {
            let facts = try await chat.lines().map { ($0.number, $0.fact) }
            let newest = facts.last { if case .person = $0.1 { true } else { false } }?.0 ?? 0
            let read = facts.compactMap { if case .learned(let covers) = $0.1 { covers } else { nil } }.max() ?? 0
            if read >= newest { return true }
            guard Date() < end else { return false }
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    private func runs() async throws -> [SavedRun] {
        var found: [SavedRun] = []
        for id in try await store.belongings(of: .owner).runs { if let run = try await store.load(id) { found.append(run) } }
        return found
    }

    /// Whether something was deleted, and is still held by an open answer.
    private var isForgetting: Bool { get async throws { try await store.facts(of: .owner).contains { $0.forgottenAt != nil } } }

    private func finishForgetting() async throws {
        guard try await isForgetting else { return }
        // Forgetting something that isn't there makes Swarm look again for what it couldn't clear before.
        try await world.forget(preferences, Preference(topic: "nothing \(UUID().uuidString)", wish: ""))
    }

    private static func words(of line: ChatLine) -> String? {
        switch line.fact {
        case .person(let message): message.text
        case .agent(let text, _): text
        default: nil
        }
    }

    /// Whether a text has these words, and not only as a part of another word.
    private static func holds(_ text: String, _ part: String) -> Bool {
        let words = { (text: String) in " " + text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ") + " " }
        return words(part).count > 2 && words(text).contains(words(part))
    }
}
