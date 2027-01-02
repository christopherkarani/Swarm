import Foundation
import Swarm

/// The spending and the budget, in one file on this phone. Every change is saved whole or not at all.
public actor Keeper {
    public struct Problem: Error, CustomStringConvertible {
        public let description: String
    }

    private struct Saved: Codable {
        var currency: String
        var budgets: [Budget] = []
        var spendings: [Spending] = []
        /// The keys of the last changes agents made, so that none is made twice after a crash.
        var made: [String] = []
    }

    private let file: URL
    private let options: Data.WritingOptions
    private let currency: String
    private let today: @Sendable () -> String
    private var loaded: Saved?

    /// - Parameters:
    ///   - currency: For a new book.
    ///   - options: Such as `.completeFileProtection` on a phone.
    public init(_ file: URL, currency: String, options: Data.WritingOptions = [], today: @escaping @Sendable () -> String = { Keeper.day(Date()) }) {
        self.file = file
        self.currency = currency
        self.options = options
        self.today = today
    }

    /// Always in our calendar, whichever one the phone shows.
    public static func day(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
    }

    private func load() throws -> Saved {
        if let loaded { return loaded }
        // A file that is there and can't be read, such as on a locked phone, must never be taken for an empty one.
        guard FileManager.default.fileExists(atPath: file.path) else { return Saved(currency: currency) }
        let data: Data
        do { data = try Data(contentsOf: file) } catch { throw Problem(description: "Your spending can't be read now. Unlock the phone and try again") }
        do { loaded = try JSONDecoder().decode(Saved.self, from: data) } catch { throw Problem(description: "The file with your spending is damaged. It was left as it is") }
        return loaded!
    }

    private func save(_ saved: Saved) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(saved).write(to: file, options: options.union(.atomic))
        loaded = saved
    }

    private func change(_ key: String? = nil, _ body: (inout Saved) throws -> Void) throws {
        var saved = try load()
        if let key {
            if saved.made.contains(key) { return }
            saved.made = saved.made.suffix(499) + [key]
        }
        try body(&saved)
        try save(saved)
    }

    // MARK: Reading

    /// This month and the last.
    public func book() throws -> Book {
        let saved = try load(), now = today(), before = monthBefore(now)
        let recent = saved.spendings.filter { $0.day.hasPrefix(now.prefix(7)) || $0.day.hasPrefix(before) }
        return Book(today: now, currency: saved.currency, budgets: saved.budgets, spendings: recent)
    }

    /// Newest first.
    public func spendings() throws -> [Spending] { Array(try load().spendings.reversed()).sorted { $0.day > $1.day } }
    func made(_ key: String) throws -> Bool { try load().made.contains(key) }
    func spending(_ id: String) throws -> Spending? { try load().spendings.first { $0.id == id } }

    // MARK: Changing

    /// Money that was already counted can't change its currency.
    public func use(_ currency: String) throws {
        try change {
            guard $0.spendings.isEmpty, $0.budgets.isEmpty else { throw Problem(description: "The currency can only change while nothing is written down") }
            $0.currency = currency
        }
    }

    /// Adds a purchase. One without a category gets the one that the same name had last time.
    @discardableResult
    public func add(_ spending: Spending, id: String = UUID().uuidString) throws -> Spending {
        if let there = try self.spending(id) { return there }
        try add([Spending(id: id, day: spending.day, what: spending.what, category: spending.category, amount: spending.amount)])
        return try self.spending(id)!
    }

    public func add(_ new: [Spending]) throws {
        try change { saved in
            let names = Self.names(saved), ids = Set(saved.spendings.map(\.id))
            var last: [String: String] = [:]
            for old in saved.spendings { if let category = old.category { last[old.what.lowercased()] = category } }
            for var one in new where !ids.contains(one.id) {
                if let category = one.category { one.category = known(category, names) } else { one.category = last[one.what.lowercased()] }
                saved.spendings.append(one)
            }
        }
    }

    public func remove(_ id: String) throws { try change { $0.spendings.removeAll { $0.id == id } } }

    /// Sorts one purchase, and all with its name that have no category yet.
    public func sort(_ id: String, into category: String) throws {
        try change { saved in
            guard let index = saved.spendings.firstIndex(where: { $0.id == id }) else { return }
            let name = known(category, Self.names(saved))
            guard !name.isEmpty else { return }
            saved.spendings[index].category = name
            Self.file(saved.spendings[index].what, name, &saved)
        }
    }

    public func deleteEverything() throws {
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        loaded = nil
    }

    private static func names(_ saved: Saved) -> [String] { categories(Book(today: "", currency: saved.currency, budgets: saved.budgets, spendings: saved.spendings)) }

    private static func file(_ what: String, _ category: String, _ saved: inout Saved) {
        for index in saved.spendings.indices where saved.spendings[index].category == nil && saved.spendings[index].what.lowercased() == what.lowercased() {
            saved.spendings[index].category = category
        }
    }

    // MARK: For the agents

    func sort(_ filing: Filing, key: String) throws { try change(key) { Self.file(filing.purchase, filing.category, &$0) } }

    /// Makes exactly the change that was agreed to, or none.
    func set(_ new: NewBudget, key: String) throws {
        try change(key) { saved in
            let index = saved.budgets.firstIndex { $0.category == new.category }
            guard budgetWords(index.map { saved.budgets[$0].amount }, saved.currency) == new.from else {
                throw Problem(description: "The budget for \(new.category) has changed since you were asked. Nothing was changed")
            }
            if new.to == noBudget {
                if let index { saved.budgets.remove(at: index) }
            } else {
                guard let amount = amount(written: new.to) else { throw Problem(description: "\(new.to) isn't an amount") }
                if let index { saved.budgets[index].amount = amount } else { saved.budgets.append(Budget(category: new.category, amount: amount)) }
            }
        }
    }
}

extension World {
    /// The code behind every tool. The app and the tests use the same.
    ///
    /// Changes to the budget and a model's sorting wait for a yes. A purchase the person just named doesn't.
    public func keeping(_ keeper: Keeper) -> World {
        providing(readBook) { try await keeper.book() }
            .providing(addSpending, happened: { _, context in try await keeper.spending(context.key) }) { spending, context in
                try await keeper.add(spending, id: context.key)
            }
            .providing(setBudget, happened: { _, context in try await keeper.made(context.key) ? Nothing() : nil }) { new, context in
                try await keeper.set(new, key: context.key)
                return Nothing()
            }
            .providing(sortPurchases, happened: { _, context in try await keeper.made(context.key) ? Nothing() : nil }) { filing, context in
                try await keeper.sort(filing, key: context.key)
                return Nothing()
            }
            .allowing(addSpending)
    }

    /// Removes runs that ended more than two days ago, as they hold a copy of what was spent.
    public func tidy(_ folder: URL, now: Date = Date()) async {
        for id in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !id.hasPrefix(".") {
            guard let run = try? await store.load(id), run.status == .done || run.status == .failed, run.startedAt < now.addingTimeInterval(-172_800) else { continue }
            try? await store.remove(id)
        }
    }
}
