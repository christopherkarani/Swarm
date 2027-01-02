import Foundation

/// Where chats are kept. ``MemoryStore``, ``FileStore`` and `PostgresStore` keep them beside the runs.
public protocol ChatStore: Sendable {
    /// Opens a chat, or returns the one that is there.
    func open(_ chat: ChatState) async throws -> ChatState
    func chat(_ id: String) async throws -> ChatState?
    /// Adds a line at the end and returns it with its number, or returns nil if the chat has a line with this id.
    func add(_ line: ChatLine, to chat: String) async throws -> ChatLine?
    /// Lines after a number, oldest first.
    func lines(of chat: String, after number: Int, limit: Int) async throws -> [ChatLine]
    /// Chats where the next turn can begin.
    func readyChats(limit: Int) async throws -> [String]
    func removeChat(_ id: String) async throws
    /// Adds to a running total and returns it. For limits.
    func count(_ key: String, adding amount: Double) async throws -> Double
}

extension MemoryStore: ChatStore {
    public func open(_ chat: ChatState) -> ChatState {
        if let known = chats[chat.id] { return known.state }
        chats[chat.id] = Talk(state: chat)
        return chat
    }

    public func chat(_ id: String) -> ChatState? { chats[id]?.state }

    public func add(_ line: ChatLine, to chat: String) throws -> ChatLine? {
        guard var talk = chats[chat] else { throw StoreError.noChat(chat) }
        guard talk.ids.insert(line.id).inserted else { return nil }
        let added = talk.state.add(line)
        talk.lines.append(added)
        chats[chat] = talk
        return added
    }

    public func lines(of chat: String, after number: Int, limit: Int) -> [ChatLine] {
        Array((chats[chat]?.lines ?? []).dropFirst(number).prefix(limit))
    }

    public func readyChats(limit: Int) -> [String] { chats.values.filter(\.state.isReady).map(\.state.id).sorted().prefix(limit).map(\.self) }
    public func removeChat(_ id: String) { chats[id] = nil }

    public func count(_ key: String, adding amount: Double) -> Double {
        totals[key, default: 0] += amount
        return totals[key]!
    }
}

/// Each chat is a folder in `chats`, with its state and its lines. Totals are small files in `totals`.
extension FileStore: ChatStore {
    private struct Entry: Codable {
        var state: ChatState
        /// How much of `lines.jsonl` the state covers. A longer file ends in a line that was never finished.
        var length = 0
    }

    private func place(_ chat: String) -> URL { folder.appendingPathComponent(".chats/\(Self.safe(chat))", isDirectory: true) }

    /// A name that is safe as a file name, and different for every id.
    package static func safe(_ id: String) -> String {
        let plain = id.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") ? $0 : "_" }
        return String(plain.prefix(80)) == id ? id : "\(String(plain.prefix(80)))_\(Fingerprint(of: id).description.prefix(8))"
    }

    private func entry(_ place: URL) throws -> Entry? {
        let file = place.appendingPathComponent("chat.json")
        return FileManager.default.fileExists(atPath: file.path) ? try Value.decoder.decode(Entry.self, from: Data(contentsOf: file)) : nil
    }

    private func save(_ entry: Entry, _ place: URL) throws { try Value.encoder.encode(entry).write(to: place.appendingPathComponent("chat.json"), options: .atomic) }

    public func open(_ chat: ChatState) async throws -> ChatState {
        let place = place(chat.id)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        return try alone(place) {
            if let known = try entry(place) { return known.state }
            try save(Entry(state: chat), place)
            return chat
        }
    }

    public func chat(_ id: String) async throws -> ChatState? { try entry(place(id))?.state }

    public func add(_ line: ChatLine, to chat: String) async throws -> ChatLine? {
        let place = place(chat), file = place.appendingPathComponent("lines.jsonl")
        guard FileManager.default.fileExists(atPath: place.path) else { throw StoreError.noChat(chat) }
        return try alone(place) {
            guard var entry = try entry(place) else { throw StoreError.noChat(chat) }
            // One empty file for each id, named by the number its line got.
            let mark = place.appendingPathComponent("id_\(Self.safe(line.id))")
            if let number = (try? String(contentsOf: mark, encoding: .utf8)).flatMap(Int.init), number <= entry.state.lines { return nil }
            let added = entry.state.add(line)
            try Data("\(added.number)".utf8).write(to: mark)
            if !FileManager.default.fileExists(atPath: file.path) { try Data().write(to: file) }
            let handle = try FileHandle(forUpdating: file)
            defer { try? handle.close() }
            try handle.truncate(atOffset: UInt64(entry.length))
            try handle.seekToEnd()
            let data = try Value.encoder.encode(added) + Data("\n".utf8)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            entry.length += data.count
            // The line counts from here on.
            try save(entry, place)
            return added
        }
    }

    public func lines(of chat: String, after number: Int, limit: Int) async throws -> [ChatLine] {
        let place = place(chat)
        guard let entry = try entry(place), entry.length > 0 else { return [] }
        let data = try Data(contentsOf: place.appendingPathComponent("lines.jsonl")).prefix(entry.length)
        return try data.split(separator: UInt8(ascii: "\n")).dropFirst(number).prefix(limit).map { try Value.decoder.decode(ChatLine.self, from: Data($0)) }
    }

    public func readyChats(limit: Int) async throws -> [String] {
        let all = folder.appendingPathComponent(".chats")
        guard FileManager.default.fileExists(atPath: all.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: all, includingPropertiesForKeys: nil)
            .compactMap { try? entry($0)?.state }.filter(\.isReady).map(\.id).sorted().prefix(limit).map(\.self)
    }

    public func removeChat(_ id: String) async throws {
        let place = place(id)
        if FileManager.default.fileExists(atPath: place.path) { try FileManager.default.removeItem(at: place) }
    }

    public func count(_ key: String, adding amount: Double) async throws -> Double {
        let all = folder.appendingPathComponent(".totals", isDirectory: true), file = all.appendingPathComponent(Self.safe(key))
        try FileManager.default.createDirectory(at: all, withIntermediateDirectories: true)
        return try alone(all) {
            let total = ((try? String(contentsOf: file, encoding: .utf8)).flatMap(Double.init) ?? 0) + amount
            if amount != 0 { try Data("\(total)".utf8).write(to: file, options: .atomic) }
            return total
        }
    }
}
