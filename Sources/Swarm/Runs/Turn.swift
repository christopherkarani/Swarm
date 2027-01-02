import Foundation

/// Which part of a chat a run answers, and what was said before it. It is saved with the run, so a bad answer
/// can be looked at and replayed exactly.
public struct Turn: Codable, Sendable, Hashable {
    /// One earlier line, and where it may go.
    public struct Past: Codable, Sendable, Hashable {
        public let said: Said
        public let limit: Reach
        /// Whether something outside had a say in it, such as an email.
        public var outside: Bool?
    }

    public let chat: String
    /// 1 for the first answer in the chat.
    public let number: Int
    /// The newest line this turn answers.
    public let covers: Int
    public let past: [Past]
    /// What was said before that, as facts.
    public var recaps: [Facts]?
    /// Where this run's input may go, when that is less than usual.
    public var limit: Reach?
    /// The lines this answers, or reads.
    public var lines: [Int]?
    /// Whether something outside had a say in the lines it reads.
    public var outside: Bool?

    /// Facts from older lines that share a limit, up to a line.
    public struct Facts: Codable, Sendable, Hashable {
        public let facts: [String]
        public let covers: Int
        public let limit: Reach
        public var outside: Bool?
    }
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
        /// The facts in the lines up to `covers` that may go to the same places as this line. Models are shown these instead.
        case recap([String], covers: Int, run: String)
        /// The person's lines up to `covers` were read for facts to remember.
        case learned(covers: Int)
        /// What was here was forgotten, because the person asked for that.
        case forgotten
        /// Someone answers this chat in the agent's place, until `givenBack`.
        case taken(by: Person)
        case givenBack
        /// What that person wrote.
        case staff(String)
        /// In the chat of the person who took another over: the id of that chat, or nil when it was given back.
        case holding(chat: String?)
        /// A spoken answer was cut off, and the person heard only this much of it.
        case heard(String)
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
    /// Whether something outside had a say in it, such as an email. Nothing is remembered from it without a yes.
    public let outside: Bool?
    public let fact: Fact

    package init(id: String, number: Int = 0, at: Date, limit: Reach, turn: Int? = nil, outside: Bool? = nil, _ fact: Fact) {
        self.id = id
        self.number = number
        self.at = at
        self.limit = limit
        self.turn = turn
        self.outside = outside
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
        case .person, .learned, .forgotten, .taken, .givenBack, .staff, .holding, .heard: nil
        case .agent(_, let run), .began(_, _, let run), .later(_, let run), .failed(_, let run), .recap(_, _, let run): run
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
    /// The newest facts for each limit.
    package private(set) var recaps: [Turn.Facts]? = nil
    private var read: Int?
    /// The newest line that was read for facts.
    package var learned: Int { read ?? 0 }
    /// How often lines were taken out. What was read before a change isn't used after it.
    package private(set) var rewrites: Int?
    package mutating func dropRecaps() {
        recaps = nil
        rewrites = (rewrites ?? 0) + 1
    }

    /// The messaging service this chat is on, and what the person is called there. Nil for chats in an app.
    public let service: String?
    public let name: String?
    /// The newest line that the service has to deliver, and the newest one it did.
    private var outgoing: Int?
    package var delivered: Int?
    /// Who answers in the agent's place.
    public private(set) var holder: Person?
    /// The chat this person answers now.
    package private(set) var holding: String?

    package init(id: String, person: Person, agent: String, service: String? = nil, name: String? = nil) {
        self.service = service
        self.name = name
        self.id = id
        self.person = person
        self.agent = agent
    }

    /// Whether an answer is being worked on.
    package var isBusy: Bool { turn > settled }
    /// Whether something was said that no turn covers.
    package var hasUnanswered: Bool { newest > covered }
    /// Whether the next turn can begin.
    public var isReady: Bool { hasUnanswered && !isBusy && holder == nil }
    /// Whether the service has something to deliver.
    package var hasNews: Bool { service != nil && (outgoing ?? 0) > (delivered ?? 0) }

    /// Takes the next line, and returns it with its number.
    package mutating func add(_ line: ChatLine) -> ChatLine {
        lines += 1
        switch line.fact {
        case .person:
            newest = lines
            if holder != nil { outgoing = lines }
        case .staff: outgoing = lines
        case .taken(let person): holder = person
        case .givenBack:
            holder = nil
            // What was written meanwhile was answered by a person.
            covered = max(covered, newest)
        case .holding(let chat): holding = chat
        case .heard: break
        case .began(let number, let covers, _):
            turn = max(turn, number)
            covered = max(covered, covers)
        case .recap(let facts, let covers, _):
            recaps = (recaps ?? []).filter { $0.limit != line.limit } + [Turn.Facts(facts: facts, covers: covers, limit: line.limit, outside: line.outside)]
        case .learned(let covers): read = max(covers, read ?? 0)
        default:
            switch line.fact {
            case .agent, .asked, .failed: outgoing = lines
            default: break
            }
            if let number = line.turn { settled = max(settled, number) }
        }
        return line.numbered(lines)
    }
}

extension ChatLine {
    /// Recaps of a chat where something was forgotten could still tell it.
    package var withoutRecap: ChatLine {
        guard case .recap = fact else { return self }
        return ChatLine(id: id, number: number, at: at, limit: limit, turn: turn, .forgotten)
    }
}
