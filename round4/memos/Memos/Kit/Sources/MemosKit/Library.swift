import Foundation
import Swarm

/// One recording and what is known about it.
public struct SavedMemo: Codable, Sendable, Identifiable, Hashable {
    public var memo: Memo
    public var name: String
    /// The sound's file name in the library's folder. Nil after the person deleted the memo.
    public var file: String?
    public var words: String?
    public var tasks: [NewTask]?
    /// The marks of the tasks that are in Reminders.
    public var added: Set<String> = []
    public var id: String { memo.id }
}

/// The app's recordings, in one folder on this device.
public actor Library {
    private let folder: URL
    private var memos: [String: SavedMemo]?

    /// - Parameter folder: Made when the first memo is saved.
    public init(_ folder: URL) { self.folder = folder }

    private var index: URL { folder.appendingPathComponent("memos.json") }

    private func all() throws -> [String: SavedMemo] {
        if let memos { return memos }
        // A list that can't be read is an error, and never an empty list: that would forget what was added.
        let found = FileManager.default.fileExists(atPath: index.path)
            ? try JSONDecoder().decode([String: SavedMemo].self, from: Data(contentsOf: index)) : [:]
        memos = found
        return found
    }

    private func save(_ memo: SavedMemo) throws {
        var new = try all()
        new[memo.id] = memo
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(new).write(to: index, options: .atomic)
        memos = new
    }

    private func find(_ id: String) throws -> SavedMemo {
        guard let memo = try all()[id] else { throw Failure(problem: "This memo isn't in the app any more") }
        return memo
    }

    /// The newest first, without the deleted ones.
    public func list() throws -> [SavedMemo] {
        try all().values.filter { $0.file != nil }.sorted { $0.memo.recordedAt > $1.memo.recordedAt }
    }

    /// Takes a copy of a sound file. The same sound again gives the memo that is there, with its first date.
    public func add(_ sound: URL, name: String, recordedAt: Date, zone: TimeZone = .current) throws -> SavedMemo {
        let id = try Self.print(of: sound)
        var memo = try all()[id] ?? SavedMemo(memo: Memo(id: id, recordedAt: recordedAt, zone: zone.identifier), name: name)
        if memo.file != nil { return memo }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = "\(id).\(sound.pathExtension.isEmpty ? "m4a" : sound.pathExtension)", place = folder.appendingPathComponent(file)
        // Left by a crash between the copy and the list.
        try? FileManager.default.removeItem(at: place)
        try FileManager.default.copyItem(at: sound, to: place)
        memo.file = file
        try save(memo)
        return memo
    }

    /// Deletes the sound and its words. What was added stays known, so the same sound can't add it again later.
    public func delete(_ id: String) throws {
        var memo = try find(id)
        let file = memo.file
        (memo.file, memo.words) = (nil, nil)
        if memo.added.isEmpty { memo.tasks = nil }
        try save(memo)
        if let file { try FileManager.default.removeItem(at: folder.appendingPathComponent(file)) }
    }

    /// Lets the model look for tasks again, such as after a no. Not once a task was added: then the list stays as it is.
    public func forgetTasks(_ id: String) throws {
        var memo = try find(id)
        guard memo.added.isEmpty else { return }
        memo.tasks = nil
        try save(memo)
    }

    /// What is said in a memo. Written down once.
    func words(_ id: String, by ears: @Sendable (URL) async throws -> String) async throws -> String {
        let memo = try find(id)
        if let words = memo.words { return words }
        guard let file = memo.file else { throw Failure(problem: "This memo was deleted") }
        let words = try await ears(folder.appendingPathComponent(file))
        // It may have changed while the recording was written down.
        var now = try find(id)
        guard now.file != nil, !words.isEmpty else { return words }
        now.words = words
        try save(now)
        return words
    }

    func tasks(_ id: String) throws -> [NewTask]? { try find(id).tasks }

    /// Keeps the first list for a memo, and returns the one that is kept.
    func keep(_ found: FoundTasks) throws -> [NewTask] {
        var memo = try find(found.memo.id)
        if let tasks = memo.tasks { return tasks }
        memo.tasks = found.tasks
        try save(memo)
        return found.tasks
    }

    func wasAdded(_ task: NewTask) throws -> Bool { try all()[task.memoID]?.added.contains(task.mark) == true }

    func noteAdded(_ task: NewTask) throws {
        var memo = try find(task.memoID)
        guard memo.added.insert(task.mark).inserted else { return }
        try save(memo)
    }

    /// A fingerprint of the sound (FNV-1a, 64 bits), read in parts because an hour is a large file.
    static func print(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        while let part = try handle.read(upToCount: 1 << 20), !part.isEmpty {
            part.withUnsafeBytes { for byte in $0 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3 } }
        }
        let text = String(hash, radix: 16)
        return String(repeating: "0", count: 16 - text.count) + text
    }
}
