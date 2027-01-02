import AVFoundation
import Foundation

/// A sound file that was brought in, before it is a memo.
struct SoundFile: Identifiable, Sendable {
    let id = UUID()
    /// A copy of this app's own.
    let copy: URL
    let name: String
    /// When it was recorded, as far as the file knows. The person can correct it.
    var recordedAt: Date

    /// Copies a file that the person chose or shared with this app.
    static func bring(_ file: URL) async throws -> SoundFile {
        let isAllowed = file.startAccessingSecurityScopedResource()
        defer { if isAllowed { file.stopAccessingSecurityScopedResource() } }
        let type = file.pathExtension.isEmpty ? "m4a" : file.pathExtension
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(type)")
        let date = await recordedAt(file)
        try FileManager.default.copyItem(at: file, to: copy)
        // What other apps share is put in an inbox, and stays there until it is deleted.
        if file.deletingLastPathComponent().lastPathComponent == "Inbox" { try? FileManager.default.removeItem(at: file) }
        return SoundFile(copy: copy, name: file.deletingPathExtension().lastPathComponent, recordedAt: date)
    }

    private static func recordedAt(_ file: URL) async -> Date {
        if let item = try? await AVURLAsset(url: file).load(.creationDate), let date = try? await item.load(.dateValue) { return min(date, Date()) }
        let values = try? file.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return [values?.creationDate, values?.contentModificationDate].compactMap { $0 }.min() ?? Date()
    }
}
