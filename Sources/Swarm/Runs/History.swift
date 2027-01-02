import Foundation

/// The saved events of a run, arranged for looking things up by step.
struct History {
    enum Result {
        case returned(Value, event: Int, limit: Reach?)
        case failed(String)
    }

    enum Change {
        case returned(Value, event: Int)
        case failed(String)
        /// It began, and nothing says how it ended.
        case cutOff
        case declined
    }

    enum Reply {
        case replied(ModelReply, event: Int)
        case failed(String)
    }

    private var byStep: [String: [Event]] = [:]
    /// The events that recorded a finished change, in order.
    private var changes: [Int] = []
    private var approved: Set<Fingerprint> = []
    private var approvedSteps: Set<String> = []
    private var declined: Set<Fingerprint> = []
    private var lastRetry = -1
    private(set) var answers = 0
    /// When each wait ends, and which ones have.
    private(set) var sleeping: [String: Date] = [:]
    private(set) var woke: Set<String> = []
    /// How many tokens the request at each step has to lose.
    private(set) var excess: [String: Int] = [:]

    init(_ run: SavedRun) {
        var questions: [String: Question] = [:]
        for event in run.events {
            byStep[event.step, default: []].append(event)
            switch event.fact {
            case .returned(_, _, change: true): changes.append(event.id)
            case .waiting(let question): questions[question.id] = question
            case .sleeping(let until): sleeping[event.step] = until
            case .tooLong(let by, _): excess[event.step, default: 0] += max(by, 20)
            case .woke: woke.insert(event.step)
            case .retried: lastRetry = event.id
            case .answered(let answer, let id, _):
                answers += 1
                guard let question = questions[id], question.kind == .approve else { continue }
                let calls = question.changes.map(\.fingerprint)
                if answer == .yes {
                    approved.formUnion(calls)
                    approvedSteps.formUnion(question.changes.map(\.step))
                } else {
                    declined.formUnion(calls)
                }
            default: break
            }
        }
    }

    func isApproved(_ call: Call) -> Bool { approved.contains(call.fingerprint) }
    func wasApproved(step: String) -> Bool { approvedSteps.contains(step) }

    /// A read counts only if the same changes had been made then as now, because a change can alter
    /// what a read finds. Nil for a function, which always finds the same.
    func read(_ call: Call, changesMade: Int?) -> Result? {
        for event in (byStep[call.step] ?? []).reversed() where changesMade == nil || changes.count(where: { $0 < event.id }) == changesMade {
            switch event.fact {
            case .returned(let value, let made, _) where made.fingerprint == call.fingerprint: return .returned(value, event: event.id, limit: event.limit)
            case .failed(let why, call.fingerprint) where event.id > lastRetry: return .failed(why)
            default: continue
            }
        }
        return nil
    }

    /// How many times a change was begun since the last retry.
    func tries(_ call: Call) -> Int {
        (byStep[call.step] ?? []).count { event in
            if event.id > lastRetry, case .began(let begun) = event.fact { begun.fingerprint == call.fingerprint } else { false }
        }
    }

    func change(_ call: Call) -> Change? {
        for event in (byStep[call.step] ?? []).reversed() {
            switch event.fact {
            case .returned(let value, let made, _) where made.fingerprint == call.fingerprint: return .returned(value, event: event.id)
            case .failed(let why, call.fingerprint): return event.id > lastRetry ? .failed(why) : nil
            case .didNotHappen(call.fingerprint): return nil
            case .began(let begun) where begun.fingerprint == call.fingerprint: return .cutOff
            default: continue
            }
        }
        return declined.contains(call.fingerprint) ? .declined : nil
    }

    func reply(at step: String, to request: Fingerprint) -> Reply? {
        for event in (byStep[step] ?? []).reversed() {
            switch event.fact {
            case .replied(let reply, request): return .replied(reply, event: event.id)
            case .failed(let why, request) where event.id > lastRetry: return .failed(why)
            default: continue
            }
        }
        return nil
    }
}
