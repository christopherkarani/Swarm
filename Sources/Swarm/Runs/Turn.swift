import Foundation

/// Which part of a chat a run answers, and what was said before it. It is saved with the run, so a bad answer
/// can be looked at and replayed exactly.
public struct Turn: Codable, Sendable, Hashable {
    /// One earlier line, and where it may go.
    public struct Past: Codable, Sendable, Hashable {
        public let said: Said
        public let limit: Reach
    }

    public let chat: String
    /// 1 for the first answer in the chat.
    public let number: Int
    /// The newest line this turn answers.
    public let covers: Int
    public let past: [Past]
}

/// One line of a chat, in the order it was saved. Lines are only ever added.
public struct ChatLine: Codable, Sendable, Hashable, Identifiable {
    public enum Fact: Codable, Sendable, Hashable {
        case person(Message)
        /// The agent's answer, and the run that made it.
        case agent(String, run: String)
        /// Work on an answer began. It covers every message up to `covers`.
        case began(turn: Int, covers: Int, run: String)
        /// An answer waits for a yes. The chat goes on meanwhile.
        case asked(Question)
        /// An answer waits for a time. The chat goes on meanwhile.
        case later(Date, run: String)
        /// There will be no answer.
        case failed(Failure, run: String)
    }

    /// The same for every try, so nothing is saved twice.
    public let id: String
    /// Its place in the chat, from 1. The store sets it.
    public internal(set) var number: Int
    public let at: Date
    /// Where this may go.
    public let limit: Reach
    /// The turn this ends or pauses.
    public let turn: Int?
    public let fact: Fact

    package init(id: String, number: Int = 0, at: Date, limit: Reach, turn: Int? = nil, _ fact: Fact) {
        self.id = id
        self.number = number
        self.at = at
        self.limit = limit
        self.turn = turn
        self.fact = fact
    }

    package func numbered(_ number: Int) -> ChatLine {
        var copy = self
        copy.number = number
        return copy
    }

    /// The run this line is about.
    public var run: String? {
        switch fact {
        case .person: nil
        case .agent(_, let run), .began(_, _, let run), .later(_, let run), .failed(_, let run): run
        case .asked(let question): question.run
        }
    }
}

/// Who a chat is with, and how far it got. Everything but the first three follows from its lines.
public struct ChatState: Codable, Sendable, Hashable {
    public let id: String
    public let person: Person
    /// The name of the agent that answers.
    public let agent: String
    public private(set) var lines = 0
    /// The person's newest line.
    package private(set) var newest = 0
    /// The newest line that a turn covers.
    package private(set) var covered = 0
    /// The newest turn that began, and the newest one that ended or made way for others.
    package private(set) var turn = 0
    private var settled = 0

    package init(id: String, person: Person, agent: String) {
        self.id = id
        self.person = person
        self.agent = agent
    }

    /// Whether an answer is being worked on.
    package var isBusy: Bool { turn > settled }
    /// Whether something was said that no turn covers.
    package var hasUnanswered: Bool { newest > covered }
    /// Whether the next turn can begin.
    public var isReady: Bool { hasUnanswered && !isBusy }

    /// Takes the next line, and returns it with its number.
    package mutating func add(_ line: ChatLine) -> ChatLine {
        lines += 1
        switch line.fact {
        case .person: newest = lines
        case .began(let number, let covers, _):
            turn = max(turn, number)
            covered = max(covered, covers)
        default: if let number = line.turn { settled = max(settled, number) }
        }
        return line.numbered(lines)
    }
}
