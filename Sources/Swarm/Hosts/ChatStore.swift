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
    /// Chats on a messaging service, the newest first. With `undelivered`, only those with lines it has to deliver.
    func chats(on service: String, undelivered: Bool, limit: Int) async throws -> [ChatState]
    /// Notes that the service delivered everything up to a line.
    func delivered(_ number: Int, in chat: String) async throws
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
    public func chats(on service: String, undelivered: Bool, limit: Int) -> [ChatState] {
        chats.values.filter { $0.state.service == service && (!undelivered || $0.state.hasNews) }
            .sorted { ($0.lines.last?.at ?? .distantPast) > ($1.lines.last?.at ?? .distantPast) }.prefix(limit).map(\.state)
    }

    public func delivered(_ number: Int, in chat: String) { chats[chat]?.state.delivered = number }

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
        /// Nil for `lines.jsonl`. A rewritten chat gets a new file.
        var file: String?
    }

    private func place(_ chat: String) -> URL { folder.appendingPathComponent(".chats/\(Self.safe(chat))", isDirectory: true) }

    /// A name that is safe as a file name, and different for every id.
    package static func safe(_ id: String) -> String {
        let plain = id.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") ? $0 : "_" }
        return String(plain.prefix(80)) == id ? id : "\(String(plain.prefix(80)))_\(Fingerprint(of: id).description.prefix(8))"
    }

    private func entry(_ place: URL) throws -> Entry? {
        try contents(place.appendingPathComponent("chat.json")).map { try Value.decoder.decode(Entry.self, from: $0) }
    }

    private func save(_ entry: Entry, _ place: URL) throws { try Value.encoder.encode(entry).write(to: place.appendingPathComponent("chat.json"), options: .atomic) }

    public func open(_ chat: ChatState) async throws -> ChatState {
        let place = place(chat.id)
        while true {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            do {
                return try alone(place) {
                    if let known = try entry(place) { return known.state }
                    try save(Entry(state: chat), place)
                    return chat
                }
            } catch StoreError.notFound {} // Deleted since the folder was made, so it is made again.
        }
    }

    public func chat(_ id: String) async throws -> ChatState? { try entry(place(id))?.state }

    public func add(_ line: ChatLine, to chat: String) async throws -> ChatLine? {
        do { return try add(line, chat, place(chat)) } catch StoreError.notFound { throw StoreError.noChat(chat) }
    }

    private func add(_ line: ChatLine, _ chat: String, _ place: URL) throws -> ChatLine? {
        try alone(place) {
            guard var entry = try entry(place) else { throw StoreError.noChat(chat) }
            let file = place.appendingPathComponent(entry.file ?? "lines.jsonl")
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
        var missing: String?
        while let entry = try entry(place), entry.length > 0 {
            let name = entry.file ?? "lines.jsonl"
            guard let data = try contents(place.appendingPathComponent(name))?.prefix(entry.length) else {
                // Rewritten since, so the lines are in a new file.
                if missing == name { throw StoreError.damaged("chat \(chat): \(name) is missing") }
                missing = name
                continue
            }
            return try data.split(separator: UInt8(ascii: "\n")).dropFirst(number).prefix(limit).map { try Value.decoder.decode(ChatLine.self, from: Data($0)) }
        }
        return []
    }

    public func readyChats(limit: Int) async throws -> [String] {
        let all = folder.appendingPathComponent(".chats")
        guard FileManager.default.fileExists(atPath: all.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: all, includingPropertiesForKeys: nil)
            .compactMap { try? entry($0)?.state }.filter(\.isReady).map(\.id).sorted().prefix(limit).map(\.self)
    }

    public func chats(on service: String, undelivered: Bool, limit: Int) async throws -> [ChatState] {
        let all = folder.appendingPathComponent(".chats")
        guard FileManager.default.fileExists(atPath: all.path) else { return [] }
        let found = try FileManager.default.contentsOfDirectory(at: all, includingPropertiesForKeys: nil).compactMap { place -> (ChatState, Date)? in
            guard let state = try? entry(place)?.state, state.service == service, !undelivered || state.hasNews else { return nil }
            let changed = try? FileManager.default.attributesOfItem(atPath: place.appendingPathComponent("chat.json").path)[.modificationDate] as? Date
            return (state, changed ?? .distantPast)
        }
        return found.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    public func delivered(_ number: Int, in chat: String) async throws {
        let place = place(chat)
        do {
            try alone(place) {
                guard var entry = try entry(place) else { return }
                entry.state.delivered = number
                try save(entry, place)
            }
        } catch StoreError.notFound {} // Deleted.
    }

    public func removeChat(_ id: String) async throws { try discard(place(id)) }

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

extension MemoryStore: FactStore {
    private func name(_ fact: SavedFact) -> [String] { [fact.person.id, fact.memory, fact.key] }
    public func save(_ fact: SavedFact) { known[name(fact)] = fact }
    public func facts(of person: Person) -> [SavedFact] { known.values.filter { $0.person == person } }
    public func remove(_ fact: SavedFact) { known[name(fact)] = nil }
    public func forgetting(before: Date, limit: Int) -> [Person] { Array(Set(known.values.filter { ($0.forgottenAt ?? .distantFuture) < before }.map(\.person)).prefix(limit)) }
    public func belongings(of person: Person) -> (runs: [String], chats: [String]) {
        (runs(of: person), chats.values.filter { $0.state.person == person }.map(\.state.id))
    }

    public func rewrite(_ lines: [ChatLine], of chat: String) {
        guard var found = chats[chat] else { return }
        for line in lines { found.lines[line.number - 1] = line }
        found.lines = found.lines.map(\.withoutRecap)
        found.state.dropRecaps()
        chats[chat] = found
    }
}

/// The facts about each person are one file in `.facts`.
extension FileStore: FactStore {
    private var allFacts: URL { folder.appendingPathComponent(".facts", isDirectory: true) }

    private func read(_ file: URL) throws -> [SavedFact] {
        try contents(file).map { try Value.decoder.decode([SavedFact].self, from: $0) } ?? []
    }

    private func change(_ person: Person, _ body: (inout [SavedFact]) -> Void) throws {
        try FileManager.default.createDirectory(at: allFacts, withIntermediateDirectories: true)
        try alone(allFacts) {
            let file = allFacts.appendingPathComponent("\(Self.safe(person.id)).json")
            var facts = try read(file)
            body(&facts)
            if facts.isEmpty { try? FileManager.default.removeItem(at: file) } else { try Value.encoder.encode(facts).write(to: file, options: .atomic) }
        }
    }

    public func save(_ fact: SavedFact) async throws {
        try change(fact.person) { facts in
            facts.removeAll { $0.memory == fact.memory && $0.key == fact.key }
            facts.append(fact)
        }
    }

    public func facts(of person: Person) async throws -> [SavedFact] { try read(allFacts.appendingPathComponent("\(Self.safe(person.id)).json")) }
    public func remove(_ fact: SavedFact) async throws { try change(fact.person) { $0.removeAll { $0 == fact } } }

    public func forgetting(before: Date, limit: Int) async throws -> [Person] {
        guard FileManager.default.fileExists(atPath: allFacts.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(at: allFacts, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
        return files.compactMap { try? read($0).first { ($0.forgottenAt ?? .distantFuture) < before }?.person }.prefix(limit).map(\.self)
    }

    public func belongings(of person: Person) async throws -> (runs: [String], chats: [String]) {
        let all = folder.appendingPathComponent(".chats")
        let places = FileManager.default.fileExists(atPath: all.path) ? try FileManager.default.contentsOfDirectory(at: all, includingPropertiesForKeys: nil) : []
        return try (runs(of: person), places.compactMap { try? entry($0)?.state }.filter { $0.person == person }.map(\.id))
    }

    public func rewrite(_ lines: [ChatLine], of chat: String) async throws {
        let place = place(chat)
        do {
            try alone(place) {
                guard var entry = try entry(place), entry.length > 0 else { return }
                let new = Dictionary(uniqueKeysWithValues: lines.map { ($0.number, $0) }), old = place.appendingPathComponent(entry.file ?? "lines.jsonl")
                let data = try Data(contentsOf: old).prefix(entry.length).split(separator: UInt8(ascii: "\n")).map { part in
                    let line = try Value.decoder.decode(ChatLine.self, from: Data(part))
                    return try Value.encoder.encode((new[line.number] ?? line).withoutRecap) + Data("\n".utf8)
                }.reduce(Data(), +)
                entry.file = "lines-\(UUID().uuidString).jsonl"
                entry.length = data.count
                entry.state.dropRecaps()
                try data.write(to: place.appendingPathComponent(entry.file!), options: .atomic)
                try save(entry, place)
                // Also those that an earlier try left behind.
                for file in try FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: nil) where file.pathExtension == "jsonl" && file.lastPathComponent != entry.file {
                    try FileManager.default.removeItem(at: file)
                }
            }
        } catch StoreError.notFound {} // The whole chat was deleted, and everything that had to go went with it.
    }
}
