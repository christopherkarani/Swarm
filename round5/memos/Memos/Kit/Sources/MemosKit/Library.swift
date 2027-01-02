import Foundation

/// The memos on this phone: their sound files, and a list of them.
public actor Library {
    private let folder: URL
    private var list: URL { folder.appendingPathComponent("memos.json") }

    public init(_ folder: URL) { self.folder = folder }

    /// The newest first.
    public func all() throws -> [Memo] {
        guard FileManager.default.fileExists(atPath: list.path) else { return [] }
        return try JSONDecoder().decode([Memo].self, from: Data(contentsOf: list)).sorted { $0.recordedAt > $1.recordedAt }
    }

    public nonisolated func sound(of memo: Memo) -> URL { folder.appendingPathComponent(memo.file) }

    /// Keeps a copy of a sound file. A memo that is there already stays as it is, with its first date.
    public func add(_ sound: URL, code: String, recordedAt: Date, timeZone: TimeZone = .current) throws -> Memo {
        var memos = try all()
        if let known = memos.first(where: { $0.code == code }) { return known }
        let end = sound.pathExtension
        let memo = Memo(code: code, file: end.isEmpty ? code : "\(code).\(end)", recordedAt: recordedAt, timeZone: timeZone.identifier)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let place = self.sound(of: memo)
        // Left from a copy that was cut off.
        try? FileManager.default.removeItem(at: place)
        try FileManager.default.copyItem(at: sound, to: place)
        memos.append(memo)
        try save(memos)
        return memo
    }

    /// For an imported file whose date is wrong.
    public func setRecorded(_ code: String, _ date: Date) throws {
        try save(try all().map { memo in
            var memo = memo
            if memo.code == code { memo.recordedAt = date }
            return memo
        })
    }

    public func remove(_ memo: Memo) throws {
        try save(try all().filter { $0.code != memo.code })
        try? FileManager.default.removeItem(at: sound(of: memo))
    }

    private func save(_ memos: [Memo]) throws { try JSONEncoder().encode(memos).write(to: list, options: .atomic) }

    // MARK: Recordings

    /// Where to record. The name says when it began, so that a recording isn't lost when the app is closed in the middle of it.
    public nonisolated func newRecording(at date: Date) throws -> URL {
        let place = folder.appendingPathComponent("recordings")
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        return place.appendingPathComponent("\(Int(date.timeIntervalSince1970)).caf")
    }

    public nonisolated func recordings() -> [(file: URL, began: Date)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder.appendingPathComponent("recordings"), includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { file in Self.began(file).map { (file, $0) } }.sorted { $0.1 < $1.1 }
    }

    public static func began(_ recording: URL) -> Date? {
        Double(recording.deletingPathExtension().lastPathComponent).map { Date(timeIntervalSince1970: $0) }
    }
}
