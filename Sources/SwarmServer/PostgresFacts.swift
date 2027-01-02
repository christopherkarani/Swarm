import Foundation
import PostgresNIO
import Swarm

extension PostgresStore: FactStore {
    public func save(_ fact: SavedFact) async throws {
        try await client.query("""
        INSERT INTO swarm_facts (person, memory, key, body, forgotten) VALUES (\(fact.person.id), \(fact.memory), \(fact.key), \(encode(fact)), \(fact.forgottenAt))
        ON CONFLICT (person, memory, key) DO UPDATE SET body = excluded.body, forgotten = excluded.forgotten
        """, logger: logger)
    }

    public func facts(of person: Person) async throws -> [SavedFact] {
        var facts: [SavedFact] = []
        for try await body in try await client.query("SELECT body FROM swarm_facts WHERE person = \(person.id)", logger: logger).decode(String.self) {
            try facts.append(decode(body, person.id))
        }
        return facts
    }

    public func remove(_ fact: SavedFact) async throws {
        // A newer fact may have taken its place meanwhile.
        try await client.query("DELETE FROM swarm_facts WHERE person = \(fact.person.id) AND memory = \(fact.memory) AND key = \(fact.key) AND body = \(encode(fact))", logger: logger)
    }

    public func forgetting(before: Date, limit: Int) async throws -> [Person] {
        try await ids("SELECT DISTINCT person FROM swarm_facts WHERE forgotten < \(before) LIMIT \(limit)").map { Person($0) }
    }

    public func belongings(of person: Person) async throws -> (runs: [String], chats: [String]) {
        try await (ids("SELECT id FROM swarm_runs WHERE person = \(person.id)"), ids("SELECT id FROM swarm_chats WHERE body::jsonb ->> 'person' = \(person.id)"))
    }

    public func rewrite(_ lines: [ChatLine], of chat: String) async throws {
        let bodies = try lines.map { try (number: $0.number, body: encode($0)) }
        do {
            try await client.withTransaction(logger: logger) { connection in
                var state: ChatState?
                for try await body in try await connection.query("SELECT body FROM swarm_chats WHERE id = \(chat) FOR UPDATE", logger: logger).decode(String.self) { state = try decode(body, chat) }
                guard var state else { return }
                for line in bodies { try await connection.query("UPDATE swarm_lines SET body = \(line.body) WHERE chat = \(chat) AND number = \(line.number)", logger: logger) }
                for try await body in try await connection.query("SELECT body FROM swarm_lines WHERE chat = \(chat) AND body LIKE '%\"recap\"%'", logger: logger).decode(String.self) {
                    let line: ChatLine = try decode(body, chat)
                    try await connection.query("UPDATE swarm_lines SET body = \(encode(line.withoutRecap)) WHERE chat = \(chat) AND number = \(line.number)", logger: logger)
                }
                state.dropRecaps()
                try await connection.query("UPDATE swarm_chats SET body = \(encode(state)) WHERE id = \(chat)", logger: logger)
            }
        } catch let error as PostgresTransactionError {
            throw error.closureError ?? error
        }
    }

    private func ids(_ query: PostgresQuery) async throws -> [String] {
        var ids: [String] = []
        for try await id in try await client.query(query, logger: logger).decode(String.self) { ids.append(id) }
        return ids
    }
}
