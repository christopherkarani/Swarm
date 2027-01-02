import Foundation
import PostgresNIO
import Swarm

extension PostgresStore: ChatStore {
    public func open(_ chat: ChatState) async throws -> ChatState {
        if let known = try await self.chat(chat.id) { return known }
        try await client.query("INSERT INTO swarm_chats (id, body) VALUES (\(chat.id), \(encode(chat))) ON CONFLICT (id) DO NOTHING", logger: logger)
        return try await self.chat(chat.id) ?? chat
    }

    public func chat(_ id: String) async throws -> ChatState? {
        for try await body in try await client.query("SELECT body FROM swarm_chats WHERE id = \(id)", logger: logger).decode(String.self) { return try decode(body, id) }
        return nil
    }

    public func add(_ line: ChatLine, to chat: String) async throws -> ChatLine? {
        do {
            return try await client.withTransaction(logger: logger) { connection in
                // This locks the chat, so lines get their numbers one at a time.
                var state: ChatState?
                for try await body in try await connection.query("SELECT body FROM swarm_chats WHERE id = \(chat) FOR UPDATE", logger: logger).decode(String.self) { state = try decode(body, chat) }
                guard var state else { throw StoreError.noChat(chat) }
                for try await _ in try await connection.query("SELECT 1 FROM swarm_lines WHERE chat = \(chat) AND id = \(line.id)", logger: logger) { return nil }
                let added = state.add(line)
                try await connection.query("INSERT INTO swarm_lines (chat, number, id, body) VALUES (\(chat), \(added.number), \(added.id), \(encode(added)))", logger: logger)
                try await connection.query("UPDATE swarm_chats SET body = \(encode(state)), ready = \(state.isReady), changed = clock_timestamp() WHERE id = \(chat)", logger: logger)
                return added
            }
        } catch let error as PostgresTransactionError {
            throw error.closureError ?? error
        }
    }

    public func lines(of chat: String, after number: Int, limit: Int) async throws -> [ChatLine] {
        var lines: [ChatLine] = []
        let rows = try await client.query("SELECT body FROM swarm_lines WHERE chat = \(chat) AND number > \(number) ORDER BY number LIMIT \(limit)", logger: logger)
        for try await body in rows.decode(String.self) { try lines.append(decode(body, chat)) }
        return lines
    }

    public func readyChats(limit: Int) async throws -> [String] {
        var ids: [String] = []
        for try await id in try await client.query("SELECT id FROM swarm_chats WHERE ready ORDER BY changed LIMIT \(limit)", logger: logger).decode(String.self) { ids.append(id) }
        return ids
    }

    public func removeChat(_ id: String) async throws { try await client.query("DELETE FROM swarm_chats WHERE id = \(id)", logger: logger) }

    public func count(_ key: String, adding amount: Double) async throws -> Double {
        let rows = try await client.query("""
        INSERT INTO swarm_totals AS t (name, total) VALUES (\(key), \(amount)) ON CONFLICT (name) DO UPDATE SET total = t.total + excluded.total RETURNING total
        """, logger: logger)
        for try await total in rows.decode(Double.self) { return total }
        return amount
    }
}
