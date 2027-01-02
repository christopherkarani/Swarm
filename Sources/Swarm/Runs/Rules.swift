/// What a host allows, as data, so that deciding the next step needs nothing else from it.
public struct Rules: Codable, Sendable, Hashable {
    /// Changes that need no yes.
    var allowed: Set<String> = []
    /// Reads that need a yes.
    var askFirst: Set<String> = []
    /// Changes the host can look up after a crash.
    var canSettle: Set<String> = []
    /// Who is asked about these tools, when it isn't the person the run is for.
    var asks: [String: Person] = [:]
    /// Who is asked about all other changes.
    var asksUnlessSaid: Person?
    /// Where each model sends what it is given.
    var models: [Role: Reach] = [:]
    /// How many tokens each model takes, for those where that matters.
    var holds: [Role: Int] = [:]
    /// Where the input and tool results may go, unless a tool sets its own limit.
    package var mayReach: Reach = .nowhere

    func needsYes(_ contract: Contract) -> Bool {
        // Remembering harms nobody, and can be undone. `next` still asks if the fact came from outside.
        if contract.memory?.kind == .remember { return false }
        return contract.does == .changes ? !allowed.contains(contract.name) : askFirst.contains(contract.name)
    }

    /// Whether a use of this tool is saved before it starts and never repeated.
    func isOnce(_ contract: Contract) -> Bool { contract.does == .changes || askFirst.contains(contract.name) }
}
