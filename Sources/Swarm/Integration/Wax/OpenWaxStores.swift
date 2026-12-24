#if SWARM_INTEGRATIONS
import Foundation

/// Keeps track of the Wax store files this process has open.
///
/// Wax holds an exclusive lock on an open store. A second open of the same file
/// in one process would wait for that lock until the first one is released,
/// which can be never.
actor OpenWaxStores {
    static let shared = OpenWaxStores()

    /// How long an open waits for a store that is still being released.
    static let releaseTimeout: Duration = .seconds(5)

    private struct Entry {
        let reservation: UUID
        weak var memory: WaxMemory?
    }

    private var entries: [String: Entry] = [:]
    private var opening: [String: Task<WaxMemory, any Error>] = [:]

    // MARK: - Sharing

    /// Returns the open memory for `url`, or opens it. Concurrent callers get
    /// the same instance.
    func memory(at url: URL, configuration: WaxMemory.Configuration) async throws -> WaxMemory {
        let key = Self.key(for: url)
        if let memory = entries[key]?.memory {
            return memory
        }
        if let task = opening[key] {
            return try await task.value
        }

        // Detached so that a cancelled caller doesn't fail the others.
        let task = Task.detached {
            try await WaxMemory(url: url, configuration: configuration)
        }
        opening[key] = task
        defer { opening[key] = nil }
        return try await task.value
    }

    /// The memory that has `url` open, if there is one.
    func openMemory(at url: URL) -> WaxMemory? {
        entries[Self.key(for: url)]?.memory
    }

    // MARK: - Reserving

    /// Reserves `url` for one memory, waiting briefly for a previous owner to go away.
    func reserve(_ url: URL) async throws -> Reservation {
        let key = Self.key(for: url)
        let deadline = ContinuousClock.now + Self.releaseTimeout
        while entries[key] != nil {
            guard ContinuousClock.now < deadline else {
                throw AgentError.internalError(
                    reason: "The memory store at \(url.path) is already open in this process. Share one memory between your agents, or give each its own store URL."
                )
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let id = UUID()
        entries[key] = Entry(reservation: id)
        return Reservation(key: key, id: id, stores: self)
    }

    func bind(_ memory: WaxMemory, to reservation: Reservation) {
        guard entries[reservation.key]?.reservation == reservation.id else { return }
        entries[reservation.key]?.memory = memory
    }

    private func release(key: String, id: UUID) {
        guard entries[key]?.reservation == id else { return }
        entries[key] = nil
    }

    /// Holds a store file until it is deallocated, together with its memory.
    final class Reservation: Sendable {
        fileprivate let key: String
        fileprivate let id: UUID
        private let stores: OpenWaxStores

        fileprivate init(key: String, id: UUID, stores: OpenWaxStores) {
            self.key = key
            self.id = id
            self.stores = stores
        }

        deinit {
            Task { [stores, key, id] in await stores.release(key: key, id: id) }
        }
    }

    private static func key(for url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }
}
#endif
