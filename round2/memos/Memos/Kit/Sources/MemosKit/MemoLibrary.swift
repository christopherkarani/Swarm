import Foundation
import Swarm

/// What the app keeps of one recording.
public struct SavedMemo: Codable, Sendable, Hashable, Identifiable {
    public enum End: String, Codable, Sendable { case added, already, noTasks, silent, declined }

    public let id: String
    public var name: String
    public let recorded: Date
    /// The day where the person was, such as 2027-01-31.
    public let day: String
    /// The name of the sound file in the memo's folder.
    public let file: String
    public var words: String?
    public var tasks: [NewTask] = []
    /// Nil until the memo is dealt with.
    public var end: End?
    /// The runs that hold the memo's words, to delete with it.
    public var runs: Set<String> = []

    public var memo: Memo { Memo(id: id, day: day) }
}

/// The recordings, what was said in them, and what came of each. Everything is in one folder on the device.
public actor MemoLibrary {
    private let folder: URL
    private var memos: [String: SavedMemo] = [:]
    private var watchers: [UUID: AsyncStream<[SavedMemo]>.Continuation] = [:]

    public init(_ folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if canImport(Darwin)
        // Otherwise the iPhone's backup would take the recordings to iCloud.
        var place = folder, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try place.setResourceValues(values)
        #endif
        for one in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            guard let data = try? Data(contentsOf: one.appendingPathComponent("memo.json")), let memo = try? JSONDecoder().decode(SavedMemo.self, from: data) else { continue }
            memos[memo.id] = memo
        }
    }

    /// Takes a copy of a recording. The same sound again gives the memo that is there already, whatever the file is called.
    ///
    /// - Parameter recorded: When it was recorded. Nil means now.
    public func add(_ sound: URL, name: String? = nil, recorded: Date? = nil, in zone: TimeZone = .current) throws -> SavedMemo {
        let id = try Self.mark(sound)
        if let known = memos[id] { return known }
        let date = recorded ?? Date()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let day = [(parts.year!, 4), (parts.month!, 2), (parts.day!, 2)].map { number, count in
            let text = String(number)
            return String(repeating: "0", count: max(0, count - text.count)) + text
        }.joined(separator: "-")

        let file = "sound." + (sound.pathExtension.isEmpty ? "m4a" : sound.pathExtension)
        let place = folder.appendingPathComponent(id)
        // What is left of a copy that was cut off has no memo.json.
        try? FileManager.default.removeItem(at: place)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: sound, to: place.appendingPathComponent(file))
        let memo = SavedMemo(id: id, name: name ?? sound.deletingPathExtension().lastPathComponent, recorded: date, day: day, file: file)
        try save(memo)
        return memo
    }

    /// The newest first.
    public var all: [SavedMemo] { memos.values.sorted { ($0.recorded, $0.id) > ($1.recorded, $1.id) } }
    public func memo(_ id: String) -> SavedMemo? { memos[id] }

    public func sound(of id: String) throws -> URL {
        guard let memo = memos[id] else { throw Failure(problem: "This memo was deleted") }
        return folder.appendingPathComponent(id).appendingPathComponent(memo.file)
    }

    /// All memos now, and again after every change.
    public func changes() -> AsyncStream<[SavedMemo]> {
        let (stream, send) = AsyncStream.makeStream(of: [SavedMemo].self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        watchers[id] = send
        send.onTermination = { _ in Task { await self.forget(id) } }
        send.yield(all)
        return stream
    }

    private func forget(_ watcher: UUID) { watchers[watcher] = nil }

    /// Deletes a memo, its sound and its words, and returns the runs to delete too. Its tasks stay in Reminders.
    public func remove(_ id: String) throws -> Set<String> {
        guard let memo = memos[id] else { return [] }
        try FileManager.default.removeItem(at: folder.appendingPathComponent(id))
        memos[id] = nil
        tell()
        return memo.runs
    }

    func wrote(_ words: String, of id: String) throws { try change(id) { $0.words = words } }
    func used(_ run: String, for id: String) throws { try change(id) { $0.runs.insert(run) } }
    public func finish(_ id: String, _ end: SavedMemo.End, _ tasks: [NewTask] = []) throws { try change(id) { $0.end = end; $0.tasks = tasks } }
    /// For another look at a memo that gave no tasks.
    public func reopen(_ id: String) throws { try change(id) { $0.end = nil } }

    /// Tasks that were made from this memo, or from another copy of it: the same words on the same day. A memo that was
    /// exported again can have other bytes.
    func tasks(madeFrom written: WrittenMemo) -> [NewTask]? {
        let words = plain(written.words)
        return all.first { one in
            (one.end == .added || one.end == .already) && (one.id == written.memo.id || one.day == written.memo.day && !words.isEmpty && one.words.map(plain) == words)
        }?.tasks
    }

    private func change(_ id: String, _ body: (inout SavedMemo) -> Void) throws {
        // Deleted meanwhile.
        guard var memo = memos[id] else { return }
        body(&memo)
        if memo != memos[id] { try save(memo) }
    }

    private func save(_ memo: SavedMemo) throws {
        try JSONEncoder().encode(memo).write(to: folder.appendingPathComponent(memo.id).appendingPathComponent("memo.json"), options: .atomic)
        memos[memo.id] = memo
        tell()
    }

    private func tell() { for watcher in watchers.values { watcher.yield(all) } }

    /// A mark for the exact content, read in parts because a memo can be an hour long.
    private static func mark(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var mark = "", isEmpty = true
        while let part = try handle.read(upToCount: 1 << 20), !part.isEmpty {
            mark = Fingerprint(of: [mark, part.base64EncodedString()]).description
            isEmpty = false
        }
        guard !isEmpty else { throw Failure(problem: "This recording is empty") }
        return String(mark.prefix(16))
    }
}
