import AVFoundation
import CryptoKit
import Foundation
import MemosKit

/// Copies a sound file into the app.
///
/// - Parameter recordedAt: Left out for an import. Then the file says when it was recorded.
/// - Returns: The memo, and whether its date is sure. The date of a file can be the date of a copy.
@concurrent func keep(_ file: URL, recordedAt: Date? = nil) async throws -> (memo: Memo, isDateSure: Bool) {
    let isLent = file.startAccessingSecurityScopedResource()
    defer { if isLent { file.stopAccessingSecurityScopedResource() } }
    var date = recordedAt
    if date == nil { date = await dateInside(file) }
    let isSure = date != nil
    let memo = try await library.add(file, code: code(of: file), recordedAt: date ?? dateOutside(file))
    return (memo, isSure)
}

/// Takes in recordings that were cut off, such as by an empty battery.
@concurrent func keepLostRecordings(except current: URL?) async {
    for (file, began) in library.recordings() where file != current {
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        if size > 0, (try? await keep(file, recordedAt: began)) == nil { continue }
        try? FileManager.default.removeItem(at: file)
    }
}

/// The same sound gives the same code.
private func code(of file: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    var hash = SHA256()
    while let piece = try handle.read(upToCount: 1 << 20), !piece.isEmpty { hash.update(data: piece) }
    return hash.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
}

/// What the recorder wrote into the file, as Voice Memos does.
private func dateInside(_ file: URL) async -> Date? {
    guard let item = try? await AVURLAsset(url: file).load(.creationDate) else { return nil }
    if let date = try? await item.load(.dateValue) { return date }
    guard let text = try? await item.load(.stringValue) else { return nil }
    return try? Date(text, strategy: .iso8601)
}

private func dateOutside(_ file: URL) -> Date {
    let values = try? file.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
    return [values?.creationDate, values?.contentModificationDate].compactMap { $0 }.min() ?? Date()
}
