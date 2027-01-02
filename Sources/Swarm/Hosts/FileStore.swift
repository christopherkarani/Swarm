import Foundation

/// Keeps each run in its own folder. Several processes on one machine can share it, such as an app
/// and its extensions, or a few workers beside each other. Use `PostgresStore` for several machines.
///
/// `run.json` never changes. `events.jsonl` only grows, one line for each saved batch, and a line
/// that a crash cut short is ignored and then removed.
public struct FileStore: RunStore {
    private struct Claim: Codable {
        var number = 0
        var until = Date.distantPast
        var wakeAt: Date?
        var question: Question?
        var askedAt: Date?
    }

    public let folder: URL
    /// - Parameter folder: Made when the first run is saved.
    public init(_ folder: URL) throws {
        self.folder = folder
    }

    private func path(_ id: String) throws -> URL {
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { throw StoreError.notFound(id) }
        return folder.appendingPathComponent(id, isDirectory: true)
    }

    public func create(_ run: SavedRun) async throws {
        let place = try path(run.id)
        guard !FileManager.default.fileExists(atPath: place.path) else { throw StoreError.alreadyExists(run.id) }
        // Built beside its final place and then renamed, so nobody sees half a run.
        let draft = folder.appendingPathComponent(".\(run.id)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: draft, withIntermediateDirectories: true)
        do {
            try write(Value.encoder.encode(run), to: draft.appendingPathComponent("run.json"))
            try write(Data(), to: draft.appendingPathComponent("events.jsonl"))
            try write(JSONEncoder().encode(Claim(wakeAt: run.wakeAt)), to: draft.appendingPathComponent("claim.json"))
            try FileManager.default.moveItem(at: draft, to: place)
        } catch {
            try? FileManager.default.removeItem(at: draft)
            if FileManager.default.fileExists(atPath: place.path) { throw StoreError.alreadyExists(run.id) }
            throw error
        }
    }

    public func load(_ id: String) async throws -> SavedRun? {
        let place = try path(id)
        guard let header = try? Data(contentsOf: place.appendingPathComponent("run.json")) else { return nil }
        do {
            let run = try Value.decoder.decode(SavedRun.self, from: header)
            guard let lines = try contents(place.appendingPathComponent("events.jsonl")) else {
                // Removed since the line above, or broken.
                if FileManager.default.fileExists(atPath: place.path) { throw StoreError.damaged("\(id): events.jsonl is missing") }
                return nil
            }
            return try SavedRun(run, adding: events(in: lines).events)
        } catch let error as StoreError {
            throw error
        } catch {
            throw StoreError.damaged("\(id): \(error)")
        }
    }

    /// Reads whole lines. A last line without its line end was never finished.
    private func events(in data: Data) throws -> (events: [Event], length: Int) {
        guard let end = data.lastIndex(of: UInt8(ascii: "\n")) else { return ([], 0) }
        let whole = data[data.startIndex ... end]
        return try (whole.split(separator: UInt8(ascii: "\n")).flatMap { try Value.decoder.decode([Event].self, from: Data($0)) }, whole.count)
    }

    public func claim(_ id: String, for seconds: Double) async throws -> Lease? {
        try locked(id) { place in
            var claim = try read(place)
            guard claim.until <= Date() else { return nil }
            claim.number += 1
            claim.until = Date(timeIntervalSinceNow: seconds)
            try save(claim, place)
            return Lease(run: id, number: claim.number)
        }
    }

    public func renew(_ lease: Lease, for seconds: Double) async throws {
        try locked(lease.run) { place in
            var claim = try held(lease, place)
            claim.until = Date(timeIntervalSinceNow: seconds)
            try save(claim, place)
        }
    }

    public func release(_ lease: Lease) async throws {
        try locked(lease.run) { place in
            guard var claim = try? held(lease, place) else { return }
            claim.until = .distantPast
            try save(claim, place)
        }
    }

    public func append(_ events: [Event], to run: SavedRun, holding lease: Lease) async throws {
        try locked(lease.run) { place in
            var claim = try held(lease, place)
            let file = place.appendingPathComponent("events.jsonl")
            let length = try self.events(in: Data(contentsOf: file)).length
            let handle = try FileHandle(forUpdating: file)
            defer { try? handle.close() }
            try handle.truncate(atOffset: UInt64(length))
            try handle.seekToEnd()
            try handle.write(contentsOf: Value.encoder.encode(events) + Data("\n".utf8))
            try handle.synchronize()
            claim.wakeAt = run.wakeAt
            claim.question = run.question
            claim.askedAt = run.question == nil ? nil : run.events.last?.at
            try save(claim, place)
        }
    }

    /// Nothing is there until the first run is saved.
    private func names() throws -> [String] {
        FileManager.default.fileExists(atPath: folder.path) ? try FileManager.default.contentsOfDirectory(atPath: folder.path) : []
    }

    public func ready(limit: Int) async throws -> [String] {
        let now = Date()
        let names = try names().filter { !$0.hasPrefix(".") }
        return names.compactMap { name -> (String, Date)? in
            guard let place = try? path(name), let claim = try? read(place), claim.until <= now, let wakeAt = claim.wakeAt, wakeAt <= now else { return nil }
            return (name, wakeAt)
        }.sorted { $0.1 < $1.1 }.prefix(limit).map(\.0)
    }

    public func questions(for person: Person, limit: Int) async throws -> [Question] {
        let names = try names().filter { !$0.hasPrefix(".") }
        let claims = names.compactMap { name in (try? path(name)).flatMap { try? read($0) } }.filter { $0.question?.person == person }
        return claims.sorted { ($0.askedAt ?? .distantPast) < ($1.askedAt ?? .distantPast) }.prefix(limit).compactMap(\.question)
    }

    public func over(before: Date, limit: Int) async throws -> [String] {
        var found: [String] = []
        for name in try names() where !name.hasPrefix(".") && found.count < limit {
            guard let claim = try? read(path(name)), claim.wakeAt == nil, claim.question == nil, let run = try? await load(name),
                  [.done, .failed].contains(run.status), let last = run.events.last, last.at < before else { continue }
            found.append(name)
        }
        return found
    }

    func runs(of person: Person) throws -> [String] {
        try names().filter { name in
            guard !name.hasPrefix("."), let header = try? Data(contentsOf: path(name).appendingPathComponent("run.json")) else { return false }
            return (try? Value.decoder.decode(SavedRun.self, from: header).person) == person
        }
    }

    public func remove(_ id: String) async throws {
        try discard(path(id))
    }

    /// Takes a folder away in one step, once nobody is changing it. Several may do this at once.
    func discard(_ place: URL) throws {
        let gone = folder.appendingPathComponent(".gone", isDirectory: true)
        try FileManager.default.createDirectory(at: gone, withIntermediateDirectories: true)
        do {
            try alone(place) {
                if rename(place.path, gone.appendingPathComponent(UUID().uuidString).path) != 0, errno != ENOENT { throw CocoaError(.fileWriteUnknown) }
            }
        } catch StoreError.notFound {}
        // Also those that a process left behind when it was killed right here.
        for old in try FileManager.default.contentsOfDirectory(at: gone, includingPropertiesForKeys: nil) { try? FileManager.default.removeItem(at: old) }
    }

    // MARK: Files

    private func held(_ lease: Lease, _ place: URL) throws -> Claim {
        let claim = try read(place)
        guard claim.number == lease.number else { throw StoreError.leaseLost(lease.run) }
        return claim
    }

    private func read(_ place: URL) throws -> Claim {
        try JSONDecoder().decode(Claim.self, from: Data(contentsOf: place.appendingPathComponent("claim.json")))
    }

    private func save(_ claim: Claim, _ place: URL) throws {
        try JSONEncoder().encode(claim).write(to: place.appendingPathComponent("claim.json"), options: .atomic)
    }

    private func write(_ data: Data, to file: URL) throws {
        try data.write(to: file)
        let handle = try FileHandle(forUpdating: file)
        try handle.synchronize()
        try handle.close()
    }

    /// Runs `body` while no other process can. The lock goes away by itself if this process dies.
    private func locked<Result>(_ id: String, _ body: (URL) throws -> Result) throws -> Result {
        let place = try path(id)
        guard FileManager.default.fileExists(atPath: place.path) else { throw StoreError.notFound(id) }
        return try alone(place) { try body(place) }
    }

    /// What a file holds, or nil if it isn't there. Looking first and then reading would fail when it is deleted in between.
    func contents(_ file: URL) throws -> Data? {
        do { return try Data(contentsOf: file) } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return nil }
    }

    /// - Throws: `StoreError.notFound` if the folder isn't there, or was deleted while this waited.
    func alone<Result>(_ place: URL, _ body: () throws -> Result) throws -> Result {
        let file = Foundation.open(place.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard file >= 0 else {
            if errno == ENOENT { throw StoreError.notFound(place.lastPathComponent) }
            throw CocoaError(.fileWriteNoPermission)
        }
        defer { close(file) }
        while flock(file, LOCK_EX) != 0 {
            guard errno == EINTR else { throw CocoaError(.fileLocking) }
        }
        // The lock may have moved away with a deleted folder, and a new folder may be in its place.
        var held = stat(), there = stat()
        guard fstat(file, &held) == 0, stat(place.appendingPathComponent("lock").path, &there) == 0, held.st_ino == there.st_ino, held.st_dev == there.st_dev else {
            throw StoreError.notFound(place.lastPathComponent)
        }
        return try body()
    }
}
