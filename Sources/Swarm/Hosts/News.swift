import Foundation

/// What `World.telling` reports about a run.
public struct News: Sendable, Identifiable {
    public enum Kind: Sendable, Hashable {
        /// It waits for a yes or no. Answer with `World.answer`.
        case question(Question)
        case done(Value)
        case failed(Failure)
    }

    public let kind: Kind
    public let run: SavedRun

    /// The same each time the same news is told.
    public var id: String {
        switch kind {
        case .question(let question): question.id
        case .done, .failed: "\(run.id).\(run.events.count)"
        }
    }

    /// Who has to hear it: the one who is asked, or the one the run is for.
    public var person: Person {
        if case .question(let question) = kind { question.person } else { run.person }
    }
}
