import Foundation
import Swarm

/// Keeps the book in one file on this device. The screen, Siri and the agents share one of these.
public actor BookFile {
    public nonisolated let file: URL
    private let currency: Currency

    /// - Parameter currency: For a book that doesn't exist yet. Later the book knows its own.
    public init(_ file: URL, currency: Currency) {
        self.file = file
        self.currency = currency
    }

    /// The book, which is empty if nothing was ever saved. A file that is locked or damaged is an error and not an empty book.
    public func read() throws -> Book {
        guard FileManager.default.fileExists(atPath: file.path) else { return Book(currency: currency) }
        let data: Data
        do { data = try Data(contentsOf: file) } catch { throw Failure(problem: "Your budget can't be read now. Unlock the phone and try again") }
        do { return try JSONDecoder().decode(Book.self, from: data) } catch {
            throw Failure(problem: "The file with your budget is damaged. It was left as it is")
        }
    }

    /// Changes the book, or leaves it as it was when this throws.
    @discardableResult
    public func change(_ body: @Sendable (inout Book) throws -> Void) throws -> Book {
        var book = try read()
        try body(&book)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        // Nobody can read it while the phone is locked.
        let options: Data.WritingOptions = [.atomic, .completeFileProtection]
        #else
        let options: Data.WritingOptions = [.atomic]
        #endif
        try JSONEncoder().encode(book).write(to: file, options: options)
        return book
    }
}
