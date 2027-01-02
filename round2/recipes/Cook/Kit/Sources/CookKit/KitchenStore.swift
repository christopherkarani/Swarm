import Foundation
import Swarm

/// Tells the person that a timer ended also when the app is closed, such as with a notification.
public protocol Alarm: Sendable {
    func set(_ timer: KitchenTimer) async
    func cancel(_ ids: [String]) async
}

/// The recipes, the place in each, and the timers, in one file. Each change is saved before it counts, so nothing is lost
/// when the app closes.
public actor KitchenStore {
    private struct Spot: Codable { var step: Int; var at: Date }
    private struct Timer: Codable { var id: String; var label: String; var ends: Date; var rang = 0; var rangAt: Date? }
    private struct Saved: Codable {
        var recipes: [Recipe] = []
        var open: String?
        var spots: [String: Spot] = [:]
        var timers: [Timer] = []
        /// Timers that were already made, so that one wish makes one timer.
        var made: [String] = []
    }

    private let file: URL
    private let alarm: (any Alarm)?
    private let now: @Sendable () -> Date
    private var saved: Saved
    private var watchers: [UUID: AsyncStream<Void>.Continuation] = [:]

    /// - Parameter folder: Made if it isn't there.
    public init(_ folder: URL, alarm: (any Alarm)? = nil, now: @escaping @Sendable () -> Date = { Date() }) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appendingPathComponent("kitchen.json")
        self.alarm = alarm
        self.now = now
        guard FileManager.default.fileExists(atPath: file.path) else { saved = Saved(); return }
        let data = try Data(contentsOf: file)
        do {
            saved = try JSONDecoder().decode(Saved.self, from: data)
        } catch {
            // Never write over recipes that can't be read.
            try FileManager.default.moveItem(at: file, to: folder.appendingPathComponent("unreadable-\(UUID().uuidString).json"))
            saved = Saved()
        }
    }

    private func change(_ body: (inout Saved) -> Void) throws {
        var copy = saved
        body(&copy)
        try JSONEncoder().encode(copy).write(to: file, options: .atomic)
        saved = copy
        for watcher in watchers.values { watcher.yield() }
    }

    /// Speaks up after each change, for a screen.
    public func changes() -> AsyncStream<Void> {
        let (stream, send) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1)), id = UUID()
        watchers[id] = send
        send.onTermination = { [weak self] _ in Task { await self?.forget(id) } }
        send.yield()
        return stream
    }

    private func forget(_ id: UUID) { watchers[id] = nil }

    // MARK: Recipes

    public var recipes: [Recipe] { saved.recipes }

    public func save(_ recipe: Recipe) throws {
        if let problem = recipe.problem { throw Failure(problem: problem) }
        try change { saved in
            if let index = saved.recipes.firstIndex(where: { $0.id == recipe.id }) { saved.recipes[index] = recipe } else { saved.recipes.append(recipe) }
            // It may have fewer steps now.
            if let spot = saved.spots[recipe.id] { saved.spots[recipe.id]?.step = min(spot.step, recipe.steps.count) }
        }
    }

    public func remove(_ id: String) throws {
        try change { saved in
            saved.recipes.removeAll { $0.id == id }
            saved.spots[id] = nil
            if saved.open == id { saved.open = nil }
        }
    }

    // MARK: The place

    public func look() -> Kitchen {
        let time = now(), open = saved.recipes.first { $0.id == saved.open }
        let titles = saved.recipes.map { recipe in
            // A dish from last week starts from the beginning. The open one never loses its place.
            Title(id: recipe.id, title: recipe.title, step: saved.spots[recipe.id].flatMap { recipe.id == saved.open || time.timeIntervalSince($0.at) < 12 * 3600 ? $0.step : nil })
        }
        let timers = saved.timers.map { KitchenTimer(id: $0.id, label: $0.label, ends: $0.ends, secondsLeft: Int($0.ends.timeIntervalSince(time).rounded(.up)), rang: $0.rang) }
        return Kitchen(recipes: titles, open: open, step: open.flatMap { saved.spots[$0.id]?.step } ?? 0, timers: timers)
    }

    @discardableResult
    public func go(to place: Place) throws -> Kitchen {
        guard let recipe = saved.recipes.first(where: { $0.id == place.recipe }) else { throw Failure(problem: "That recipe isn't there any more") }
        let spot = Spot(step: min(max(place.step, 0), recipe.steps.count), at: now())
        try change { $0.open = recipe.id; $0.spots[recipe.id] = spot }
        return look()
    }

    /// Puts the open recipe away. Its place is kept for the day.
    public func close() throws { try change { $0.open = nil } }

    // MARK: Timers

    /// - Parameter key: The same key twice makes one timer.
    public func start(_ timer: NewTimer, key: String = UUID().uuidString) async throws {
        guard !saved.made.contains(key) else { return }
        let new = Timer(id: UUID().uuidString, label: timer.label, ends: now().addingTimeInterval(Double(timer.seconds)))
        try change { $0.timers.append(new); $0.made = $0.made.suffix(50) + [key] }
        await alarm?.set(KitchenTimer(id: new.id, label: new.label, ends: new.ends, secondsLeft: timer.seconds, rang: 0))
    }

    public func stop(_ ids: [String]) async throws {
        try change { $0.timers.removeAll { ids.contains($0.id) } }
        await alarm?.cancel(ids)
    }

    /// Timers that have to be called out now: at once, and then every so often until the person says something, five times at most.
    func due(every seconds: Double) -> [KitchenTimer] {
        let time = now(), waiting = Set(saved.timers.filter { $0.ends <= time && $0.rang < 5 && ($0.rangAt.map { time.timeIntervalSince($0) >= seconds } ?? true) }.map(\.id))
        return look().timers.filter { waiting.contains($0.id) }
    }

    func rang(_ id: String) throws {
        let time = now()
        try change { saved in
            guard let index = saved.timers.firstIndex(where: { $0.id == id }) else { return }
            saved.timers[index].rang += 1
            saved.timers[index].rangAt = time
        }
    }
}

extension World {
    /// Gives the cooking agent this kitchen. Nothing here needs a yes: a step or a timer is easily put right by saying so.
    public func cooking(with kitchen: KitchenStore) -> World {
        providing(lookAround) { await kitchen.look() }
            .providing(goTo) { try await kitchen.go(to: $0) }
            .providing(startTimer) { timer, context in
                try await kitchen.start(timer, key: context.key)
                return Nothing()
            }
            .providing(stopTimers) { ids in
                try await kitchen.stop(ids)
                return Nothing()
            }
            .allowing(goTo, startTimer, stopTimers)
    }
}
