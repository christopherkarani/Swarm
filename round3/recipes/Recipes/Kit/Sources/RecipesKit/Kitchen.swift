import Foundation
import Swarm

@Generable public enum PlaceNews: String { case here, started, resumed, atFirst, atEnd, noSuchStep }

/// Where the person is in the recipe.
@Generable public struct Place {
    public var title: String
    /// The first is 1.
    public var step: Int
    public var count: Int
    /// The step as the recipe has it.
    public var text: String
    public var news: PlaceNews
}

@Generable public struct TimerSet {
    public var seconds: Int
    public var label: String?
    public var ringsWhenClosed: Bool
}

@Generable public struct TimerLeft {
    /// Such as "7 minute timer".
    public var name: String
    /// Seconds.
    public var left: Int
}

public struct KitchenTimer: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let label: String?
    public let seconds: Int
    public let end: Date

    /// "pasta timer", or "7 minute timer".
    public var name: String {
        if let label { return "\(label) timer" }
        return spoken(seconds: seconds).replacingOccurrences(of: #"(hour|minute|second)s"#, with: "$1", options: .regularExpression) + " timer"
    }

    public func announcement(now: Date) -> String {
        let late = Int(now.timeIntervalSince(end))
        return late < 60 ? "Time's up! The \(name) is done." : "Time's up! The \(name) ended \(spoken(seconds: late / 60 * 60)) ago."
    }
}

/// Recipes, the place in each and the timers, in one file on the phone.
public actor Kitchen {
    public struct Entry: Codable, Sendable, Hashable, Identifiable {
        public var recipe: Recipe
        /// Nil before the first step was heard. One more than there are steps after the last one.
        public var step: Int?
        public var id: String { recipe.id }
        /// The step to show.
        public var shown: Int { min(max(step ?? 1, 1), recipe.steps.count) }
        public var isUnderWay: Bool { (step ?? 0) > 1 && step! <= recipe.steps.count }
    }

    private struct Saved: Codable {
        var recipes: [Entry] = []
        var open: String?
        var timers: [KitchenTimer] = []
    }

    public enum Problem: Error, CustomStringConvertible {
        case noSteps, noRecipe
        public var description: String {
            switch self {
            case .noSteps: "I found no steps in this text. Put each step on a line of its own."
            case .noRecipe: "No recipe is open."
            }
        }
    }

    private let file: URL
    private let now: @Sendable () -> Date
    private var loaded: Saved?

    public init(folder: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        file = folder.appendingPathComponent("kitchen.json")
        self.now = now
    }

    /// A file that can't be read is an error, and is never replaced by an empty one.
    private func saved() throws -> Saved {
        if let loaded { return loaded }
        let found = FileManager.default.fileExists(atPath: file.path) ? try JSONDecoder().decode(Saved.self, from: Data(contentsOf: file)) : Saved()
        loaded = found
        return found
    }

    private func change<Result>(_ body: (inout Saved) throws -> Result) throws -> Result {
        var saved = try saved()
        let result = try body(&saved)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(saved).write(to: file, options: .atomic)
        loaded = saved
        return result
    }

    // MARK: Recipes

    public func recipes() throws -> [Entry] { try saved().recipes }

    @discardableResult
    public func add(_ text: String) throws -> Recipe {
        guard let recipe = Recipe(pasted: text) else { throw Problem.noSteps }
        try change { $0.recipes.insert(Entry(recipe: recipe), at: 0) }
        return recipe
    }

    public func remove(_ id: String) throws { try change { $0.recipes.removeAll { $0.id == id } } }

    /// From now on, commands are about this one.
    public func open(_ id: String) throws {
        try change { saved in
            guard saved.recipes.contains(where: { $0.id == id }) else { throw Problem.noRecipe }
            saved.open = id
        }
    }

    public func current() throws -> Entry {
        let saved = try saved()
        guard let entry = saved.recipes.first(where: { $0.id == saved.open }) else { throw Problem.noRecipe }
        return entry
    }

    // MARK: The place

    /// Moves, and saves the new place before anything is said.
    public func move(_ wish: Wish) throws -> Place {
        if wish.kind == .greet { return try greet() }
        let entry = try current(), count = entry.recipe.steps.count
        let number = max(wish.number, 1), now = entry.step ?? 1
        var step = now, news = PlaceNews.here
        switch wish.kind {
        case .next: step = now + number
        case .back: step = now - number
        case .start: step = 1
        case .step:
            if (1 ... count).contains(wish.number) { step = wish.number } else { news = .noSuchStep }
        default: step = min(now, count)
        }
        if step > count { step = count + 1; news = news == .here ? .atEnd : news }
        if step < 1 { step = 1; news = .atFirst }
        return try save(step, news)
    }

    /// The start of cooking: where the person was, or the first step.
    private func greet() throws -> Place {
        let entry = try current()
        return try save(entry.isUnderWay ? entry.shown : 1, entry.isUnderWay ? .resumed : .started)
    }

    private func save(_ step: Int, _ news: PlaceNews) throws -> Place {
        try change { saved in
            guard let index = saved.recipes.firstIndex(where: { $0.id == saved.open }) else { throw Problem.noRecipe }
            saved.recipes[index].step = step
            let entry = saved.recipes[index]
            return Place(title: entry.recipe.title, step: entry.shown, count: entry.recipe.steps.count, text: entry.recipe.steps[entry.shown - 1], news: news)
        }
    }

    // MARK: Timers

    /// In the order in which they end.
    public func timers() throws -> [KitchenTimer] { try saved().timers.sorted { $0.end < $1.end } }

    public func setTimer(seconds: Int, label: String?) throws -> KitchenTimer {
        let timer = KitchenTimer(id: UUID().uuidString, label: label, seconds: seconds, end: now().addingTimeInterval(Double(seconds)))
        try change { $0.timers.append(timer) }
        return timer
    }

    public func timersLeft() throws -> [TimerLeft] {
        try timers().map { TimerLeft(name: $0.name, left: max(0, Int($0.end.timeIntervalSince(now()).rounded(.up)))) }
    }

    /// Takes away the timer that is meant, and returns it. Nothing when it isn't clear which one that is.
    public func cancelTimers(_ wish: Wish) throws -> [KitchenTimer] {
        let all = try timers()
        let meant: [KitchenTimer]
        if wish.label == "all" {
            meant = all
        } else if wish.number > 0 {
            meant = all.filter { $0.seconds == wish.number }
        } else if let label = wish.label {
            meant = all.filter { $0.label == label }
        } else { meant = all }
        guard meant.count == 1 || wish.label == "all" else { return [] }
        for timer in meant { try removeTimer(timer.id) }
        return meant
    }

    public func removeTimer(_ id: String) throws { try change { $0.timers.removeAll { $0.id == id } } }

    public func dueTimers() throws -> [(timer: KitchenTimer, text: String)] {
        try timers().filter { $0.end <= now() }.map { ($0, $0.announcement(now: now())) }
    }
}

/// Says that the time is up, for as long as this task runs. A timer is only taken away once it was heard, so one that ended
/// while the app was closed is announced when it opens.
///
/// - Parameter say: Returns what was heard of it.
public func ringTimers(of kitchen: Kitchen, every seconds: Double = 0.25, ringing: @Sendable (KitchenTimer) async -> Void = { _ in }, say: @Sendable (String) async -> String) async {
    while !Task.isCancelled {
        for due in (try? await kitchen.dueTimers()) ?? [] {
            await ringing(due.timer)
            // Someone may talk over it.
            for _ in 0 ..< 3 where !Task.isCancelled {
                if await say(due.text).count * 2 >= due.text.count { break }
                try? await Task.sleep(for: .seconds(seconds))
            }
            if !Task.isCancelled { try? await kitchen.removeTimer(due.timer.id) }
        }
        try? await Task.sleep(for: .seconds(seconds))
    }
}
