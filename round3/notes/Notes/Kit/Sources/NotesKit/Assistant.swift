import Foundation
import Observation
import Swarm

/// One thing said, as the screen shows it.
public struct Bubble: Sendable, Hashable, Identifiable {
    public enum Who: Sendable { case person, assistant, problem }
    public let id: String
    public let who: Who
    public let text: String

    /// What a saved line shows, or nil for those that are only for Swarm.
    init?(_ line: ChatLine) {
        switch line.fact {
        case .person(let message): (who, text) = (.person, message.text)
        case .agent(let words, _): (who, text) = (.assistant, words)
        case .failed(let failure, _): (who, text) = (.problem, "No answer: \(failure.problem)")
        default: return nil
        }
        id = line.id
    }

    init(sending text: String) { (id, who, self.text) = ("sending", .person, text) }
}

/// Everything behind the chat screen and the "What I remember" screen. The screens only show it.
@Observable @MainActor public final class Assistant {
    public private(set) var bubbles: [Bubble] = []
    /// The answer so far, while it is being written.
    public private(set) var writing = ""
    public private(set) var isAnswering = false
    /// Why an answer waits. The message is saved, and `goOn` tries again.
    public private(set) var paused: String?
    /// What went wrong with the last thing the person did.
    public var problem: String?
    /// What is remembered, newest first.
    public private(set) var known: [Preference] = []
    /// Whether what was said last is still being read for things to remember.
    public private(set) var isLearning = false

    private let world: World
    private let remembered: Remembered
    private var chat: Chat
    /// Goes up when the chat is cleared, so that an old answer doesn't come back onto the screen.
    private var age = 0

    public init(_ world: World) {
        self.world = world
        remembered = Remembered(world: world)
        chat = Self.newChat(world)
    }

    private static func newChat(_ world: World) -> Chat { world.chat("notes-\(UUID().uuidString)", with: notesAssistant) }

    /// Call when the app starts: shows the chat as it was, and finishes an answer that was cut off.
    public func open() async {
        do {
            if let facts = world.store as? any FactStore, let id = try await facts.belongings(of: .owner).chats.first { chat = world.chat(id, with: notesAssistant) }
            // What was said is there before anything slow.
            try await load()
            try await remembered.tidyUp()
            try await load()
        } catch { problem = Self.words(error) }
        await goOn()
    }

    /// Sends a message and waits for its answer. Returns false if the message wasn't saved, so that the screen can give it back.
    @discardableResult
    public func send(_ text: String) async -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isAnswering else { return false }
        bubbles.append(Bubble(sending: text))
        let id = UUID().uuidString
        await follow(chat.send(text, id: id))
        // Its line has the message's id. If it isn't there, nothing was saved.
        return bubbles.contains { $0.id == "in \(id)" }
    }

    /// Goes on with an answer that waits or was cut off.
    public func goOn() async {
        guard !isAnswering else { return }
        await follow(chat.carryOn())
    }

    private func follow(_ updates: AsyncThrowingStream<Chat.Update, any Error>) async {
        let started = age
        (isAnswering, paused, problem, writing) = (true, nil, nil, "")
        var failure: String?
        do {
            for try await update in updates where started == age {
                switch update {
                case .text(let soFar): writing = soFar
                case .paused(let why): paused = why
                // This agent changes nothing, so it never asks.
                case .question, .done: break
                }
            }
        } catch { failure = Self.words(error) }
        guard started == age else { return }
        do { try await load() } catch { failure = failure ?? Self.words(error) }
        guard started == age else { return }
        (isAnswering, writing) = (false, "")
        // A failed answer is a line of the chat already.
        if bubbles.last?.who != .problem { problem = failure }
        Task { await learned() }
    }

    private func load() async throws {
        let started = age, lines = try await chat.lines(), facts = try await remembered.all()
        guard started == age else { return }
        bubbles = lines.compactMap(Bubble.init)
        known = facts
    }

    /// Waits until Swarm has read the newest answered message for things to remember, and shows those. Before the app is
    /// put away it should get this time. If it doesn't, the message is read after the next answer.
    public func learned(within seconds: Double = 25) async {
        let started = age, end = Date(timeIntervalSinceNow: seconds)
        do {
            while started == age, Date() < end, try await !Self.isRead(chat.lines()) {
                isLearning = true
                try await Task.sleep(for: .milliseconds(100))
            }
            if !isAnswering, started == age { try await load() }
        } catch {}
        isLearning = false
    }

    private static func isRead(_ lines: [ChatLine]) -> Bool {
        var answered = 0, read = 0, answers: Set<Int> = []
        for line in lines { if case .agent = line.fact, let turn = line.turn { answers.insert(turn) } }
        for line in lines {
            switch line.fact {
            case .began(let turn, let covers, _) where answers.contains(turn): answered = max(answered, covers)
            case .learned(let covers): read = max(read, covers)
            default: break
            }
        }
        return read >= answered
    }

    // MARK: What is remembered

    /// Returns whether it went well. If not, `problem` says why.
    @discardableResult
    public func correct(_ old: Preference, topic: String, wish: String) async -> Bool {
        let new = Preference(topic: topic.trimmingCharacters(in: .whitespacesAndNewlines), wish: wish.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !new.topic.isEmpty, !new.wish.isEmpty else { problem = "Write what it is about, and what you want."; return false }
        guard new != old else { return true }
        return await change { try await self.remembered.correct(old, to: new) }
    }

    /// Deletes one thing for good, with the parts of the chat that tell it, or with the whole chat.
    @discardableResult
    public func forget(_ old: Preference, withChat: Bool = false) async -> Bool {
        if !withChat, isAnswering { problem = "\(AnswerIsOpen())"; return false }
        if withChat { startAnew() }
        return await change {
            if withChat { try await self.remembered.clearChat() }
            try await self.remembered.forget(old)
        }
    }

    /// Clears the chat. What is remembered stays.
    public func clearChat() async {
        startAnew()
        await change { try await self.remembered.clearChat() }
    }

    /// Deletes the chat and everything that is remembered. The notes stay.
    public func forgetEverything() async {
        startAnew()
        await change { try await self.remembered.forgetEverything() }
    }

    private func startAnew() {
        age += 1
        (bubbles, writing, isAnswering, paused, isLearning) = ([], "", false, nil, false)
        chat = Self.newChat(world)
    }

    @discardableResult
    private func change(_ body: () async throws -> Void) async -> Bool {
        problem = nil
        do { try await body() } catch { problem = Self.words(error) }
        do { try await load() } catch { problem = problem ?? Self.words(error) }
        return problem == nil
    }

    private static func words(_ error: any Error) -> String { (error as? Failure)?.problem ?? "\(error)" }
}
