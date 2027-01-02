import Foundation
import Logging
import PostgresNIO
import Swarm

/// Keeps runs in Postgres, so any number of servers can share them.
///
/// ```swift
/// let client = PostgresClient(configuration: configuration)
/// let store = PostgresStore(client)
/// // Run `client.run()` beside your server, as PostgresNIO asks, then once:
/// try await store.prepare()
/// ```
///
/// Leases use the database's clock, so servers don't have to agree on the time.
public struct PostgresStore: RunStore {
    let client: PostgresClient
    let logger: Logger

    public init(_ client: PostgresClient, logger: Logger = Logger(label: "swarm.postgres")) {
        self.client = client
        self.logger = logger
    }

    /// Creates the tables if they aren't there. Safe to call from every server when it starts.
    public func prepare() async throws {
        try await client.withTransaction(logger: logger) { connection in
            // Two servers creating the same table at once would fail without this lock.
            try await connection.query("SELECT pg_advisory_xact_lock(7927321)", logger: logger)
            try await connection.query("""
            CREATE TABLE IF NOT EXISTS swarm_runs (
                id text PRIMARY KEY, person text NOT NULL, body text NOT NULL,
                wake_at timestamptz, question text, asked_at timestamptz,
                lease_number bigint NOT NULL DEFAULT 0, lease_until timestamptz NOT NULL DEFAULT '-infinity')
            """, logger: logger)
            try await connection.query("""
            CREATE TABLE IF NOT EXISTS swarm_events (
                run text NOT NULL REFERENCES swarm_runs(id) ON DELETE CASCADE, id bigint NOT NULL, body text NOT NULL, PRIMARY KEY (run, id))
            """, logger: logger)
            // Who is asked, when that isn't the person the run is for.
            try await connection.query("ALTER TABLE swarm_runs ADD COLUMN IF NOT EXISTS asks text", logger: logger)
            try await connection.query("""
            CREATE TABLE IF NOT EXISTS swarm_chats (id text PRIMARY KEY, body text NOT NULL, ready boolean NOT NULL DEFAULT false, changed timestamptz NOT NULL DEFAULT clock_timestamp())
            """, logger: logger)
            try await connection.query("""
            CREATE TABLE IF NOT EXISTS swarm_lines (
                chat text NOT NULL REFERENCES swarm_chats(id) ON DELETE CASCADE, number bigint NOT NULL, id text NOT NULL, body text NOT NULL,
                PRIMARY KEY (chat, number), UNIQUE (chat, id))
            """, logger: logger)
            try await connection.query("CREATE TABLE IF NOT EXISTS swarm_totals (name text PRIMARY KEY, total double precision NOT NULL)", logger: logger)
            try await connection.query("""
            CREATE TABLE IF NOT EXISTS swarm_facts (
                person text NOT NULL, memory text NOT NULL, key text NOT NULL, body text NOT NULL, forgotten timestamptz, PRIMARY KEY (person, memory, key))
            """, logger: logger)
            try await connection.query("CREATE INDEX IF NOT EXISTS swarm_facts_forgotten ON swarm_facts (forgotten) WHERE forgotten IS NOT NULL", logger: logger)
            try await connection.query("ALTER TABLE swarm_chats ADD COLUMN IF NOT EXISTS service text, ADD COLUMN IF NOT EXISTS news boolean NOT NULL DEFAULT false", logger: logger)
            try await connection.query("CREATE INDEX IF NOT EXISTS swarm_chats_service ON swarm_chats (service, changed) WHERE service IS NOT NULL", logger: logger)
            try await connection.query("CREATE INDEX IF NOT EXISTS swarm_chats_ready ON swarm_chats (changed) WHERE ready", logger: logger)
            try await connection.query("CREATE INDEX IF NOT EXISTS swarm_runs_wake ON swarm_runs (wake_at) WHERE wake_at IS NOT NULL", logger: logger)
            try await connection.query("CREATE INDEX IF NOT EXISTS swarm_runs_person ON swarm_runs (person, asked_at) WHERE question IS NOT NULL", logger: logger)
            try await connection.query("CREATE INDEX IF NOT EXISTS swarm_runs_asks ON swarm_runs (coalesce(asks, person), asked_at) WHERE question IS NOT NULL", logger: logger)
        }
    }

    public func create(_ run: SavedRun) async throws {
        let body = try encode(run)
        let rows = try await client.query("""
        INSERT INTO swarm_runs (id, person, body, wake_at) VALUES (\(run.id), \(run.person.id), \(body), \(run.wakeAt))
        ON CONFLICT (id) DO NOTHING RETURNING id
        """, logger: logger)
        for try await _ in rows { return }
        throw StoreError.alreadyExists(run.id)
    }

    public func load(_ id: String) async throws -> SavedRun? {
        var run: SavedRun?
        for try await body in try await client.query("SELECT body FROM swarm_runs WHERE id = \(id)", logger: logger).decode(String.self) {
            run = try decode(body, id)
        }
        guard let run else { return nil }
        var events: [Event] = []
        for try await body in try await client.query("SELECT body FROM swarm_events WHERE run = \(id) ORDER BY id", logger: logger).decode(String.self) {
            try events.append(decode(body, id))
        }
        return SavedRun(run, adding: events)
    }

    public func claim(_ id: String, for seconds: Double) async throws -> Lease? {
        let rows = try await client.query("""
        UPDATE swarm_runs SET lease_number = lease_number + 1, lease_until = clock_timestamp() + make_interval(secs => \(seconds))
        WHERE id = \(id) AND lease_until <= clock_timestamp() RETURNING lease_number
        """, logger: logger)
        for try await number in rows.decode(Int.self) { return Lease(run: id, number: number) }
        for try await _ in try await client.query("SELECT 1 FROM swarm_runs WHERE id = \(id)", logger: logger) { return nil }
        throw StoreError.notFound(id)
    }

    public func renew(_ lease: Lease, for seconds: Double) async throws {
        let rows = try await client.query("""
        UPDATE swarm_runs SET lease_until = clock_timestamp() + make_interval(secs => \(seconds))
        WHERE id = \(lease.run) AND lease_number = \(lease.number) RETURNING id
        """, logger: logger)
        for try await _ in rows { return }
        throw StoreError.leaseLost(lease.run)
    }

    public func release(_ lease: Lease) async throws {
        try await client.query("UPDATE swarm_runs SET lease_until = '-infinity' WHERE id = \(lease.run) AND lease_number = \(lease.number)", logger: logger)
    }

    public func append(_ events: [Event], to run: SavedRun, holding lease: Lease) async throws {
        let bodies = try events.map { try (id: $0.id, body: encode($0)) }
        let question = try run.question.map { try encode($0) }
        let askedAt = question == nil ? nil : events.last?.at
        do {
            try await client.withTransaction(logger: logger) { connection in
                // This locks the row, so nobody can claim the run until these events are in.
                let rows = try await connection.query("""
                UPDATE swarm_runs SET wake_at = \(run.wakeAt), question = \(question), asks = \(run.question?.person.id), asked_at = \(askedAt)
                WHERE id = \(lease.run) AND lease_number = \(lease.number) RETURNING id
                """, logger: logger)
                var isHeld = false
                for try await _ in rows { isHeld = true }
                guard isHeld else { throw StoreError.leaseLost(lease.run) }
                for event in bodies {
                    try await connection.query("INSERT INTO swarm_events (run, id, body) VALUES (\(lease.run), \(event.id), \(event.body))", logger: logger)
                }
            }
        } catch let error as PostgresTransactionError {
            throw error.closureError ?? error
        }
    }

    public func ready(limit: Int) async throws -> [String] {
        let rows = try await client.query("""
        SELECT id FROM swarm_runs WHERE wake_at <= clock_timestamp() AND lease_until <= clock_timestamp() ORDER BY wake_at LIMIT \(limit)
        """, logger: logger)
        var ids: [String] = []
        for try await id in rows.decode(String.self) { ids.append(id) }
        return ids
    }

    public func questions(for person: Person, limit: Int) async throws -> [Question] {
        let rows = try await client.query("""
        SELECT question FROM swarm_runs WHERE coalesce(asks, person) = \(person.id) AND question IS NOT NULL ORDER BY asked_at LIMIT \(limit)
        """, logger: logger)
        var questions: [Question] = []
        for try await body in rows.decode(String.self) { try questions.append(decode(body, person.id)) }
        return questions
    }

    public func over(before: Date, limit: Int) async throws -> [String] {
        // A run that is over waits for nothing: no time, no answer, no worker.
        let rows = try await client.query("""
        SELECT r.id FROM swarm_runs r JOIN LATERAL (SELECT body FROM swarm_events WHERE run = r.id ORDER BY id DESC LIMIT 1) e ON true
        WHERE r.wake_at IS NULL AND r.question IS NULL AND r.lease_until <= clock_timestamp() AND e.body::jsonb->>'at' < \(before.formatted(.iso8601))
        """, logger: logger)
        var ids: [String] = []
        for try await id in rows.decode(String.self) { ids.append(id) }
        var found: [String] = []
        for id in ids where found.count < limit {
            guard let run = try await load(id), [.done, .failed].contains(run.status), let last = run.events.last, last.at < before else { continue }
            found.append(id)
        }
        return found
    }

    public func remove(_ id: String) async throws {
        try await client.query("DELETE FROM swarm_runs WHERE id = \(id)", logger: logger)
    }

    func encode(_ value: some Encodable) throws -> String { try Value(encoding: value).json }

    func decode<T: Decodable>(_ body: String, _ id: String) throws -> T {
        do { return try JSONDecoder().decode(Value.self, from: Data(body.utf8)).decoded() } catch { throw StoreError.damaged("\(id): \(error)") }
    }
}
