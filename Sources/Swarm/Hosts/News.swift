import Foundation

/// What `World.telling` reports about a run.
public struct News: Sendable, Identifiable {
    public enum Kind: Sendable, Hashable {
        /// It waits for a yes or no. Answer with `World.answer`.
        case question(Question)
        case done(Value)
        case failed(Failure)
        /// It can't go on for ten minutes or more, such as with a wrong key or a used up budget. It is tried again at
        /// this date, or when someone resumes it if there is none.
        case paused(String, until: Date?)
    }

    public let kind: Kind
    public let run: SavedRun

    /// The same each time the same news is told.
    public var id: String {
        switch kind {
        case .question(let question): question.id
        case .done, .failed, .paused: "\(run.id).\(run.events.count)"
        }
    }

    /// Who has to hear it: the one who is asked, or the one the run is for.
    public var person: Person {
        if case .question(let question) = kind { question.person } else { run.person }
    }
}
