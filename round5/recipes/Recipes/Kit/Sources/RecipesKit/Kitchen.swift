import Foundation
import Swarm

public struct CookTimer: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    /// Such as "pasta". Empty without one.
    public var name: String
    public var seconds: Int
    public var ends: Date

    public var title: String { name.isEmpty ? "\(spokenLength) timer" : "\(name) timer" }
    private var spokenLength: String { spokenTime(seconds).replacingOccurrences(of: #"(hour|minute|second)s"#, with: "$1", options: .regularExpression) }

    /// Never words that could be taken for a command, in case the microphone hears them.
    public func announcement(at now: Date) -> String {
        let late = Int(now.timeIntervalSince(ends))
        return late < 60 ? "Time's up. Your \(title) is over." : "Your \(title) was over \(spokenTime(late / 60 * 60)) ago."
    }
}

/// Everything that is kept: recipes, the place in each, and timers.
public struct Book: Codable, Sendable, Hashable {
    public var recipes: [Recipe] = []
    public var places: [String: Int] = [:]
    public var open: String?
    public var isPaused = false
    public var timers: [CookTimer] = []
    /// The last changes that were made, so that none is made twice after a crash.
    var made: [String] = []
    /// A cleared chat counts its answers from 1 again, so the same key can come back in another conversation.
    var conversation = ""

    public init() {}
    public var recipe: Recipe? { recipes.first { $0.id == open } }
    /// The step the person is at, from 0. The number of steps means that they are through.
    public var place: Int { recipe.map { min(places[$0.id] ?? 0, $0.steps.count) } ?? 0 }
}

/// Rings when the app isn't open. In the app it is a notification.
public protocol Bell: Sendable {
    /// Returns false if it can't ring.
    func ring(_ timer: CookTimer) async -> Bool
    func cancel(_ timer: CookTimer) async
}

public actor Kitchen {
    private let file: URL
    private let now: @Sendable () -> Date
    private var loaded: Book?

    public init(file: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.file = file
        self.now = now
    }

    public func book() throws -> Book {
        if let loaded { return loaded }
        var book = Book()
        if FileManager.default.fileExists(atPath: file.path) {
            let data = try Data(contentsOf: file)
            do { book = try JSONDecoder().decode(Book.self, from: data) } catch {
                // Kept aside, so nothing is lost by beginning again.
                try data.write(to: file.appendingPathExtension("damaged"))
            }
        }
        loaded = book
        return book
    }

    /// Saves before it counts.
    private func change<Result>(_ body: (inout Book) throws -> Result) throws -> Result {
        var book = try book()
        let result = try body(&book)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(book).write(to: file, options: .atomic)
        loaded = book
        return result
    }

    // MARK: On the screen

    public func save(_ recipe: Recipe) throws {
        try change { book in
            if let index = book.recipes.firstIndex(where: { $0.id == recipe.id }) { book.recipes[index] = recipe } else { book.recipes.insert(recipe, at: 0) }
        }
    }

    public func remove(_ id: String) throws {
        try change { book in
            book.recipes.removeAll { $0.id == id }
            book.places[id] = nil
            if book.open == id { book.open = nil }
        }
    }

    /// Opens a recipe where the person left it, or at its start if they were through.
    public func open(_ id: String) throws {
        try change { book in
            book.open = id
            if let recipe = book.recipe, book.place >= recipe.steps.count { book.places[id] = 0 }
        }
    }

    // MARK: By voice

    /// Call it when the chat was cleared, before a conversation begins.
    public func beginConversation() throws { try change { $0.conversation = UUID().uuidString } }

    /// - Parameter key: The same for every try of one change.
    @discardableResult
    public func walk(_ order: Order, key: String = UUID().uuidString) throws -> String {
        try change { book in
            guard let recipe = book.recipe else { return "Choose a recipe on the screen first." }
            let last = recipe.steps.count, before = book.place
            if !Self.isNew(key, &book) { return Self.step(recipe, before) }
            if order.kind == .pause {
                book.isPaused = true
                return ""
            }
            let goal = switch order.kind {
            case .goOn: before + (book.isPaused ? 0 : 1)
            case .goTo: order.count == 0 ? last - 1 : order.count - 1
            default: before + order.count
            }
            book.isPaused = false
            if order.kind == .goTo, goal >= last { return "There are only \(last) steps. " + Self.step(recipe, before) }
            let place = min(max(goal, 0), last)
            book.places[recipe.id] = place
            return (goal < 0 ? "This is the first one. " : "") + Self.step(recipe, place)
        }
    }

    private static func step(_ recipe: Recipe, _ place: Int) -> String {
        place >= recipe.steps.count ? "That was the last step. Enjoy your meal." : "Step \(place + 1) of \(recipe.steps.count). \(recipe.steps[place])"
    }

    private static func isNew(_ key: String, _ book: inout Book) -> Bool {
        let key = "\(book.conversation) \(key)"
        if book.made.contains(key) { return false }
        book.made = book.made.suffix(19) + [key]
        return true
    }

    public func page() throws -> Page {
        let book = try book()
        return Page(ingredients: book.recipe?.ingredients ?? [], steps: book.recipe?.steps ?? [], notes: book.recipe?.notes ?? [], place: book.place)
    }

    // MARK: Timers

    /// Nil if there is no time to take. Without one in the order, it is the only one in the step that is open.
    func add(_ order: Order, key: String) throws -> (timer: CookTimer, isFromRecipe: Bool)? {
        try change { book in
            let key = "\(book.conversation) \(key)"
            if let timer = book.timers.first(where: { $0.id == key }) { return (timer, order.count == 0) }
            let step = book.recipe.flatMap { $0.steps.indices.contains(book.place) ? $0.steps[book.place] : nil } ?? ""
            let times = Words.durations(step)
            guard let seconds = order.count > 0 ? order.count : times.count == 1 ? times[0] : nil else { return nil }
            let timer = CookTimer(id: key, name: order.text, seconds: seconds, ends: now().addingTimeInterval(Double(seconds)))
            book.timers.append(timer)
            return (timer, order.count == 0)
        }
    }

    public func removeTimer(_ id: String) throws { try change { $0.timers.removeAll { $0.id == id } } }

    /// The timers an order means, and those that run.
    func meant(_ order: Order) throws -> (found: [CookTimer], all: [CookTimer]) {
        let all = try book().timers
        if order.text == "all" { return (all, all) }
        if order.text.isEmpty, order.count == 0 { return (all.count == 1 ? all : [], all) }
        return (Array(all.filter { (order.text.isEmpty || $0.name == order.text) && (order.count == 0 || $0.seconds == order.count) }.prefix(1)), all)
    }

    public func timeLeft() throws -> String {
        let timers = try book().timers.sorted { $0.ends < $1.ends }
        if timers.isEmpty { return "No timer is running." }
        return readOut(timers.map { timer in
            let left = Int(timer.ends.timeIntervalSince(now()).rounded(.up))
            return left > 0 ? "The \(timer.title) has \(spokenTime(left)) to go" : "The \(timer.title) is over"
        })
    }

    public func overdue() throws -> [CookTimer] {
        let time = now()
        return try book().timers.filter { $0.ends <= time }.sorted { $0.ends < $1.ends }
    }

    /// Announces each timer that is over, until the task is cancelled. One that was talked over is said again, three times at most.
    ///
    /// - Parameter say: Says it as soon as nobody talks, and returns what was heard: nothing when the conversation is off.
    public func announceTimers(every seconds: Double = 0.5, bell: any Bell, _ say: @Sendable (String) async throws -> String) async {
        var tries: [String: Int] = [:]
        while !Task.isCancelled {
            for timer in (try? overdue()) ?? [] {
                let text = timer.announcement(at: now())
                let heard = (try? await say(text)) ?? ""
                // It may have been cancelled while this waited for its turn. Saying it once more does no harm.
                if heard.isEmpty { continue }
                tries[timer.id, default: 0] += 1
                if heard.count >= text.count || tries[timer.id]! >= 3 {
                    try? removeTimer(timer.id)
                    await bell.cancel(timer)
                }
            }
            try? await Task.sleep(for: .seconds(seconds))
        }
    }
}

extension World {
    /// The code behind every tool. The app and the tests share it. Nothing asks first: a wrong step or timer is undone by a word.
    public func cooking(in kitchen: Kitchen, bell: any Bell) -> World {
        providing(walk) { order, context in try await kitchen.walk(order, key: context.key) }
            .providing(setTimer) { order, context in
                guard let (timer, isFromRecipe) = try await kitchen.add(order, key: context.key) else {
                    return "For how long? Say it like this: timer for ten minutes."
                }
                let rings = await bell.ring(timer)
                // Not in words that would set another timer if the microphone heard them.
                return "\(isFromRecipe ? "The recipe's time is \(spokenTime(timer.seconds)). " : "")I'll call you in \(spokenTime(timer.seconds))\(timer.name.isEmpty ? "" : ", for \(timer.name)")."
                    + (rings ? "" : " Keep the app open, because notifications are off.")
            }
            .providing(cancelTimer) { order in
                let (found, all) = try await kitchen.meant(order)
                if all.isEmpty { return "No timer is running." }
                if found.isEmpty { return "Which one? You have the " + all.map(\.title).joined(separator: " and the ") + "." }
                for timer in found {
                    try await kitchen.removeTimer(timer.id)
                    await bell.cancel(timer)
                }
                return found.count == 1 ? "The \(found[0].title) is off." : "All of them are off."
            }
            .providing(timeLeft) { try await kitchen.timeLeft() }
            .providing(readPage) { try await kitchen.page() }
            .allowing(walk, setTimer, cancelTimer)
    }
}
