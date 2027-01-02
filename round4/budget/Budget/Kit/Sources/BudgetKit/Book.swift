import Foundation
import Swarm

/// One purchase, or a refund.
@Generable public struct Purchase {
    public var id: String
    /// Such as 2027-01-31.
    public var day: String
    /// What it was, such as Bakery.
    public var what: String
    /// Paid, or below zero for a refund.
    public var cents: Int
    /// One of the book's categories.
    public var category: String?
}

extension Purchase: Identifiable {}

/// What may be spent on one category in one month.
@Generable public struct MonthBudget {
    /// Such as 2027-01.
    public var month: String
    public var category: String
    public var cents: Int
}

/// Everything the person entered.
public struct Book: Codable, Sendable, Equatable {
    public internal(set) var currency: String
    public internal(set) var categories: [String] = []
    public internal(set) var purchases: [Purchase] = []
    public internal(set) var budgets: [MonthBudget] = []
    /// Goes up with every change.
    public internal(set) var revision = 0

    public init(currency: String) { self.currency = currency }

    /// The name as it is written in the book, when that category is there.
    public func category(named name: String) -> String? { matchingCategory(name, categories) }

    public func budget(_ month: String, _ category: String) -> Int? {
        budgets.first { $0.month == month && $0.category == category }?.cents
    }

    /// Newest first.
    public func purchases(in month: String) -> [Purchase] {
        purchases.filter { $0.day.hasPrefix(month + "-") }.sorted { ($0.day, $0.id) > ($1.day, $1.id) }
    }

    /// Adds a purchase, or replaces the one with the same id.
    public mutating func save(_ purchase: Purchase) throws {
        var purchase = purchase
        purchase.what = purchase.what.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !purchase.what.isEmpty else { throw Failure(problem: "Write what it was") }
        guard purchase.cents != 0, purchase.cents.magnitude <= Money.most else { throw Failure(problem: "Write an amount above zero") }
        guard Day.date(purchase.day) != nil else { throw Failure(problem: "There is no day \(purchase.day)") }
        if let name = purchase.category {
            guard let known = category(named: name) else { throw Failure(problem: "There is no category \(name)") }
            purchase.category = known
        }
        if let index = purchases.firstIndex(where: { $0.id == purchase.id }) { purchases[index] = purchase } else { purchases.append(purchase) }
    }

    public mutating func deletePurchase(_ id: String) { purchases.removeAll { $0.id == id } }

    /// For a suggestion the person took. Never replaces a category that the person chose meanwhile.
    public mutating func sort(_ id: String, into name: String) throws {
        guard let index = purchases.firstIndex(where: { $0.id == id }) else { throw Failure(problem: "That purchase is no longer there") }
        guard purchases[index].category == nil else { throw Failure(problem: "\(purchases[index].what) already has a category") }
        guard let known = category(named: name) else { throw Failure(problem: "There is no category \(name)") }
        purchases[index].category = known
    }

    public mutating func addCategory(_ name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Failure(problem: "Write a name for the category") }
        guard category(named: name) == nil else { throw Failure(problem: "\(name) is already there") }
        categories.append(name)
    }

    /// Only one that nothing uses, so that no purchase or budget changes with it.
    public mutating func deleteCategory(_ name: String) throws {
        guard !purchases.contains(where: { $0.category == name }) else { throw Failure(problem: "\(name) still has purchases") }
        guard !budgets.contains(where: { $0.category == name }) else { throw Failure(problem: "\(name) still has a budget. Remove that first") }
        categories.removeAll { $0 == name }
    }

    /// Only for a new book: amounts are never converted.
    public mutating func setCurrency(_ code: String) throws {
        guard purchases.isEmpty, budgets.isEmpty else { throw Failure(problem: "The currency can only change while the book is empty") }
        currency = code
    }

    /// Internal: the app can only get here through the `set_budgets` agent, which asks first.
    mutating func setBudget(_ month: String, _ category: String, _ cents: Int?) {
        budgets.removeAll { $0.month == month && $0.category == category }
        if let cents { budgets.append(MonthBudget(month: month, category: category, cents: cents)) }
    }

    func budgetText(_ month: String, _ category: String) -> String { budget(month, category).map { Money.text($0, currency) } ?? noBudget }
}

func matchingCategory(_ name: String, _ categories: [String]) -> String? {
    func plain(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    return categories.first { plain($0) == plain(name) }
}

/// Keeps the book in one file. It is read each time and never held in memory, so that a locked phone gives nothing away.
public actor BookStore {
    private let file: URL
    private let newCurrency: String
    public init(_ file: URL, newCurrency: String) {
        self.file = file
        self.newCurrency = newCurrency
    }

    /// An empty book when there is none yet. Throws when there is one that can't be read now, as on a locked phone.
    public func read() throws -> Book {
        let data: Data
        do { data = try Data(contentsOf: file) } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return Book(currency: newCurrency)
        } catch {
            throw Failure(problem: "Your book can't be opened now. Unlock the phone and try again")
        }
        do { return try JSONDecoder().decode(Book.self, from: data) } catch {
            throw Failure(problem: "Your book is damaged, so it was left as it is")
        }
    }

    /// Changes the book and saves it whole. When anything throws, nothing is changed.
    @discardableResult
    public func change(_ body: @Sendable (inout Book) throws -> Void) throws -> Book {
        var book = try read()
        let before = book
        try body(&book)
        guard book != before else { return book }
        book.revision += 1
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        let options: Data.WritingOptions = [.atomic, .completeFileProtection]
        #else
        let options: Data.WritingOptions = .atomic
        #endif
        try JSONEncoder().encode(book).write(to: file, options: options)
        return book
    }

    func month(_ month: String) throws -> MonthBook {
        let book = try read()
        return MonthBook(
            month: month, revision: book.revision, currency: book.currency, categories: book.categories,
            purchases: book.purchases(in: month), budgets: book.budgets.filter { $0.month == month }
        )
    }
}
