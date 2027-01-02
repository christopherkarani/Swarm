import Foundation
import Observation
import Swarm

/// Everything the chat and the memory screen show. The views only draw it.
@Observable @MainActor public final class ChatScreen {
    public struct Bubble: Sendable, Hashable, Identifiable {
        public enum Who: Sendable, Hashable { case person, assistant, problem }
        public let id: Int
        public let who: Who
        public let text: String
    }

    public enum Phase: Sendable, Hashable {
        case idle
        /// With the answer so far.
        case answering(String)
        /// Saved. ``goOn()`` tries again.
        case paused(String)
    }

    public private(set) var bubbles: [Bubble] = []
    public private(set) var phase = Phase.idle
    /// What is remembered, newest first.
    public private(set) var facts: [Preference] = []
    /// Whether the last message is being looked through for wishes.
    public private(set) var isLearning = false
    /// Something that went wrong, for an alert.
    public var problem: String?

    private let assistant: Assistant
    /// Asks the system for time to finish when the person leaves the app. Call what it returns at the end.
    private let keepingAwake: @MainActor () -> @MainActor () -> Void
    /// Goes up when the chat is cleared. What an older answer still has to say is then left out.
    private var round = 0
    private var isOpen = false
    private var work: Task<Void, Never>?

    public init(_ assistant: Assistant, keepingAwake: @escaping @MainActor () -> @MainActor () -> Void = { {} }) {
        self.assistant = assistant
        self.keepingAwake = keepingAwake
    }

    public var isAnswering: Bool { if case .answering = phase { true } else { false } }
    /// What is being made or looked through can't be deleted at the same time.
    public var canDelete: Bool { !isAnswering && !isLearning }

    /// Shows what was said before, and goes on with what was open when the app last closed.
    public func open() async {
        guard !isOpen else { return }
        isOpen = true
        await trying { try await self.assistant.tidyUp() }
        await refresh()
        // Only an answer that is open shows as one.
        if let last = bubbles.last, last.who == .person { follow(assistant.chat.carryOn()) }
    }

    /// Returns false if it can't be sent now, so that the words can stay in the field.
    @discardableResult
    public func send(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isOpen, !text.isEmpty, !isAnswering else { return false }
        bubbles.append(Bubble(id: (bubbles.last?.id ?? 0) + 1, who: .person, text: text))
        follow(assistant.chat.send(text))
        return true
    }

    public func goOn() {
        guard case .paused = phase else { return }
        follow(assistant.chat.carryOn())
    }

    /// For tests: waits until the answer is out and was looked through.
    public func settles() async { await work?.value }

    // MARK: What it remembers

    public func correct(_ fact: Preference, to wish: String) async {
        await trying { try await self.assistant.correct(fact, to: wish) }
        await refresh()
    }

    public func forget(_ fact: Preference, clearingChat: Bool) async {
        guard canDelete else { return }
        if clearingChat { startOver() }
        await trying {
            switch try await self.assistant.forget(fact, clearingChat: clearingChat) {
            case .nothing: break
            case .wordsInChat: self.problem = "It is forgotten, but the chat still has these words in it. Clear the chat to delete them too."
            case .openAnswer: self.problem = "It is forgotten, but the paused answer in the chat still holds it. It goes when that answer is finished, or when you clear the chat."
            }
        }
        await refresh()
    }

    public func clearChat() async {
        guard canDelete else { return }
        startOver()
        await trying { try await self.assistant.clearChat() }
        await refresh()
    }

    public func forgetEverything() async {
        guard canDelete else { return }
        startOver()
        await trying { try await self.assistant.forgetEverything() }
        await refresh()
    }

    // MARK: Inside

    private func startOver() {
        round += 1
        work?.cancel()
        phase = .idle
        bubbles = []
    }

    private func follow(_ updates: AsyncThrowingStream<Chat.Update, any Error>) {
        let round = round, done = keepingAwake()
        phase = .answering("")
        work = Task {
            defer { done() }
            var isDone = false, pause: String?, failure: String?
            do {
                for try await update in updates where round == self.round {
                    switch update {
                    case .text(let soFar): phase = .answering(soFar)
                    case .done: isDone = true
                    case .paused(let why): pause = why
                    // The assistant changes nothing, so it has nothing to ask.
                    case .question: pause = "It waits for an answer"
                    }
                }
            } catch {
                failure = Self.words(error)
            }
            guard round == self.round else { return }
            isLearning = isDone
            await refresh()
            phase = pause.map(Phase.paused) ?? .idle
            // A failed answer is a line in the chat. A message that couldn't be saved isn't.
            if let failure, bubbles.last?.who != .problem { problem = failure }
            guard isDone else { return }
            _ = try? await assistant.learns()
            guard round == self.round else { return }
            await refresh()
            isLearning = false
        }
    }

    private func refresh() async {
        let round = round
        await trying {
            let lines = try await self.assistant.chat.lines(), facts = try await self.assistant.remembered()
            guard round == self.round else { return }
            self.bubbles = lines.compactMap(Self.bubble)
            self.facts = facts
        }
    }

    private static func bubble(_ line: ChatLine) -> Bubble? {
        switch line.fact {
        case .person(let message): Bubble(id: line.number, who: .person, text: message.text)
        case .agent(let text, _): Bubble(id: line.number, who: .assistant, text: text)
        case .failed(let failure, _): Bubble(id: line.number, who: .problem, text: "No answer: \(failure.problem)")
        default: nil
        }
    }

    private func trying(_ body: () async throws -> Void) async {
        do { try await body() } catch { problem = Self.words(error) }
    }

    private static func words(_ error: any Error) -> String { (error as? Failure)?.problem ?? "\(error)" }
}
