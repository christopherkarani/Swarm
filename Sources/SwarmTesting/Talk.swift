import Foundation
import Swarm

/// A chat in a test: say something, then look at what came back.
///
/// ```swift
/// let talk = Talk(with: shopHelper, in: world)
/// try await talk.says("Order 1182 never came. I want my money back.")
/// #expect(talk.waitingFor(refund)?.cents == 2_000)
/// #expect(talk.asked == "owner-7")
/// try await talk.answers(.yes)
/// #expect(talk.reply == "Your money is on its way.")
/// ```
public final class Talk: Sendable {
    private struct State {
        var replies: [String] = []
        var question: Question?
        var paused: String?
    }

    public let chat: Chat
    private let world: World
    private let state = Locked(State())

    /// - Parameter person: Who is writing.
    public init(with agent: Agent<Message, String>, in world: World, for person: Person = "customer", id: String = UUID().uuidString) {
        self.world = world
        chat = world.chat(id, with: agent, for: person)
    }

    /// Sends a message, and returns the answer, or nil if it has to wait for something.
    @discardableResult
    public func says(_ text: String, images: [Image] = []) async throws -> String? { try await take(chat.send(Message(text, images: images))) }

    /// Answers the open question, as the person who was asked.
    @discardableResult
    public func answers(_ answer: Answer) async throws -> String? {
        guard let question else { throw Failure(problem: "No question is open", fix: "Look at `question` first") }
        return try await take(chat.answer(question, answer, by: question.person))
    }

    /// Goes on with what was paused, such as after moving a `TestClock` forward.
    @discardableResult
    public func goesOn() async throws -> String? {
        guard let run = try await chat.lines().last(where: { $0.run != nil })?.run else { return nil }
        return try await take(chat.carryOn(run))
    }

    /// Waits until Swarm has looked for facts in what was said, for a world with `learning`. That happens after an answer is out.
    public func learns() async throws {
        for _ in 0 ..< 2000 {
            if let state = try await world.chats.chat(chat.id), state.covered <= state.learned { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw Failure(problem: "Nothing was learned within 10 seconds", fix: "Give the world `.learning(memory)`, and let the scripted model answer the request for facts")
    }

    private func take(_ updates: AsyncThrowingStream<Chat.Update, any Error>) async throws -> String? {
        state.with { $0.question = nil; $0.paused = nil }
        for try await update in updates {
            switch update {
            case .text: break
            case .question(let question): state.with { $0.question = question }
            case .paused(let why): state.with { $0.paused = why }
            case .done(let reply):
                state.with { $0.replies.append(reply) }
                return reply
            }
        }
        return nil
    }

    /// The newest answer.
    public var reply: String? { replies.last }
    public var replies: [String] { state.with { $0.replies } }
    /// What is being asked now.
    public var question: Question? { state.with { $0.question } }
    /// Who is being asked now.
    public var asked: Person? { question?.person }
    /// Why the last message wasn't answered yet.
    public var paused: String? { state.with { $0.paused } }

    /// What a tool would be given, if it is waiting for a yes.
    public func waitingFor<Input, Output>(_ tool: Tool<Input, Output>) -> Input? {
        question?.changes.first { $0.tool == tool.contract.name }.flatMap { try? $0.input.decoded() }
    }
}

/// A clock that a test moves, for agents that wait.
///
/// ```swift
/// let clock = TestClock()
/// let world = World("test", models: …).using(clock)
/// clock.advance(days: 3)
/// ```
public final class TestClock: Sendable {
    private let time: Locked<Date>
    public init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) { time = Locked(start) }
    public var now: Date { time.with { $0 } }
    public func advance(days: Int = 0, hours: Int = 0, minutes: Int = 0) { time.with { $0 += Double(days * 86400 + hours * 3600 + minutes * 60) } }
}

extension World {
    /// Takes the time from a test. Stores still use the real clock to say which runs are ready.
    public func using(_ clock: TestClock) -> World {
        var copy = self
        copy.now = { clock.now }
        return copy
    }
}
