import Foundation

/// The right to add to a run for a while. Only one process has it at a time.
public struct Lease: Sendable, Hashable {
    public let run: String
    /// Grows with every claim, so a process that was frozen for too long can't write over a newer one.
    public let number: Int
    public init(run: String, number: Int) {
        self.run = run
        self.number = number
    }
}

public enum StoreError: Error, Sendable, Hashable, CustomStringConvertible {
    case alreadyExists(String)
    /// Another process took the run over. Nothing was written.
    case leaseLost(String)
    /// Another process is working on it now.
    case busy(String)
    case notFound(String)
    case damaged(String)
    case noChat(String)

    public var description: String {
        switch self {
        case .alreadyExists(let id): "There is already a run called \(id)"
        case .leaseLost(let id): "Another process has taken over run \(id)"
        case .busy(let id): "Another process is working on run \(id). If that process died, the run is free after 30 seconds"
        case .notFound(let id): "There is no run called \(id)"
        case .noChat(let id): "There is no chat called \(id)"
        case .damaged(let what): "Saved data can't be read: \(what)"
        }
    }
}

/// Where runs are kept. Several processes may share one.
public protocol RunStore: Sendable {
    func create(_ run: SavedRun) async throws
    func load(_ id: String) async throws -> SavedRun?
    /// Takes the run for `seconds`, or returns nil if someone else has it.
    func claim(_ id: String, for seconds: Double) async throws -> Lease?
    /// Extends a claim, also one whose time ran out while nobody else took the run. A phone stops an app at any moment,
    /// and a closed laptop sleeps. Throws `StoreError.leaseLost` if it is no longer held.
    func renew(_ lease: Lease, for seconds: Double) async throws
    func release(_ lease: Lease) async throws
    /// Adds events, all or none. `run` already has them, and says when it can go on and what it asks.
    /// Throws `StoreError.leaseLost`, and writes nothing, if the claim is no longer held.
    func append(_ events: [Event], to run: SavedRun, holding lease: Lease) async throws
    /// Runs that nobody is working on and that could go on now, oldest first.
    func ready(limit: Int) async throws -> [String]
    /// What this person is being asked, oldest first.
    func questions(for person: Person, limit: Int) async throws -> [Question]
    func remove(_ id: String) async throws
    /// Runs that were over before a time, for `World.clearRuns`. A store without this gives none.
    func over(before: Date, limit: Int) async throws -> [String]
}

extension RunStore {
    public func over(before: Date, limit: Int) async throws -> [String] { [] }
}

/// Keeps runs in memory, for tests and for runs that may be forgotten.
public actor MemoryStore: RunStore {
    private struct Entry {
        var run: SavedRun
        var wakeAt: Date?
        var number = 0
        var until = Date.distantPast
    }

    private var entries: [String: Entry] = [:]
    struct Talk {
        var state: ChatState
        var lines: [ChatLine] = []
        var ids: Set<String> = []
    }

    var chats: [String: Talk] = [:]
    var totals: [String: Double] = [:]
    var known: [[String]: SavedFact] = [:]
    func runs(of person: Person) -> [String] { entries.values.filter { $0.run.person == person }.map(\.run.id) }
    public init() {}

    public func create(_ run: SavedRun) throws {
        guard entries[run.id] == nil else { throw StoreError.alreadyExists(run.id) }
        entries[run.id] = Entry(run: run, wakeAt: run.wakeAt)
    }

    public func load(_ id: String) -> SavedRun? { entries[id]?.run }

    public func claim(_ id: String, for seconds: Double) throws -> Lease? {
        guard var entry = entries[id] else { throw StoreError.notFound(id) }
        guard entry.until <= Date() else { return nil }
        entry.number += 1
        entry.until = Date(timeIntervalSinceNow: seconds)
        entries[id] = entry
        return Lease(run: id, number: entry.number)
    }

    private func held(_ lease: Lease) throws -> Entry {
        guard let entry = entries[lease.run], entry.number == lease.number else { throw StoreError.leaseLost(lease.run) }
        return entry
    }

    public func renew(_ lease: Lease, for seconds: Double) throws {
        var entry = try held(lease)
        entry.until = Date(timeIntervalSinceNow: seconds)
        entries[lease.run] = entry
    }

    public func release(_ lease: Lease) {
        guard var entry = try? held(lease) else { return }
        entry.until = .distantPast
        entries[lease.run] = entry
    }

    public func append(_ events: [Event], to run: SavedRun, holding lease: Lease) throws {
        var entry = try held(lease)
        entry.run.events += events
        entry.wakeAt = run.wakeAt
        entries[lease.run] = entry
    }

    public func ready(limit: Int) -> [String] {
        let now = Date()
        return entries.values.filter { ($0.wakeAt ?? .distantFuture) <= now && $0.until <= now }
            .sorted { $0.wakeAt! < $1.wakeAt! }.prefix(limit).map(\.run.id)
    }

    public func questions(for person: Person, limit: Int) -> [Question] {
        let asking = entries.values.map(\.run).filter { $0.question?.person == person }
        return asking.sorted { $0.events.last!.at < $1.events.last!.at }.prefix(limit).compactMap(\.question)
    }

    public func remove(_ id: String) { entries[id] = nil }

    public func over(before: Date, limit: Int) -> [String] {
        entries.values.filter { [.done, .failed].contains($0.run.status) && $0.run.events.last!.at < before }.prefix(limit).map(\.run.id)
    }
}
