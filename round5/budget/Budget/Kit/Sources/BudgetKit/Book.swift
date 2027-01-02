import Foundation
import Swarm

/// Something the person bought, or got money back for.
public struct Purchase: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    public var what: String
    /// Such as 2027-01-31.
    public var day: String
    /// In the smallest coin. Below zero for a refund.
    public var coins: Int
    /// Nil if it isn't in a category yet.
    public var category: String?

    public init(id: UUID = UUID(), what: String, day: String, coins: Int, category: String?) {
        (self.id, self.what, self.day, self.coins, self.category) = (id, what, day, coins, category)
    }

    public var isRefund: Bool { coins < 0 }
}

/// Everything the app knows: categories, purchases, and a budget for each category and month.
public struct Book: Codable, Sendable, Hashable {
    struct Budget: Codable, Sendable, Hashable {
        var category: String
        var month: String
        /// Nil after a budget was taken away.
        var coins: Int?
        /// The change that set it, to find out after a crash whether that was made.
        var key: String
    }

    public let currency: Currency
    /// Goes up with every change.
    public private(set) var revision = 0
    public private(set) var categories: [String] = []
    public private(set) var purchases: [Purchase] = []
    private(set) var budgets: [Budget] = []

    public init(currency: Currency) { self.currency = currency }

    public func purchases(in month: Month) -> [Purchase] {
        purchases.filter { $0.day.hasPrefix(month.id + "-") }.sorted { $0.day > $1.day }
    }

    public func budget(for category: String, in month: Month) -> Int? {
        budgets.first { $0.category == category && $0.month == month.id }?.coins
    }

    // MARK: What the person changes by hand

    /// Adds a purchase, or replaces the one with the same id.
    public mutating func save(_ purchase: Purchase) throws {
        var purchase = purchase
        purchase.what = purchase.what.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !purchase.what.isEmpty, purchase.what.count <= 200 else { throw Failure(problem: "Say in a few words what it was") }
        guard Day.date(purchase.day) != nil else { throw Failure(problem: "There is no day \(purchase.day)") }
        guard purchase.coins != 0, purchase.coins.magnitude <= Currency.most else { throw Failure(problem: "Give an amount above zero") }
        if let category = purchase.category, !categories.contains(category) { throw Failure(problem: "There is no category \(category)") }
        if let index = purchases.firstIndex(where: { $0.id == purchase.id }) { purchases[index] = purchase } else { purchases.append(purchase) }
        revision += 1
    }

    public mutating func removePurchase(_ id: UUID) {
        purchases.removeAll { $0.id == id }
        revision += 1
    }

    public mutating func addCategory(_ typed: String) throws {
        let name = typed.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !name.isEmpty, name.count <= 40 else { throw Failure(problem: "Give the category a short name") }
        guard name.caseInsensitiveCompare(noCategory) != .orderedSame, !categories.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw Failure(problem: "There is already a category \(name)")
        }
        categories.append(name)
        revision += 1
    }

    /// Only an unused one: a budget never goes away without a yes.
    public mutating func removeCategory(_ name: String) throws {
        guard !purchases.contains(where: { $0.category == name }) else { throw Failure(problem: "\(name) still has purchases") }
        guard !budgets.contains(where: { $0.category == name && $0.coins != nil }) else { throw Failure(problem: "\(name) still has a budget") }
        categories.removeAll { $0 == name }
        budgets.removeAll { $0.category == name }
        revision += 1
    }

    // MARK: Budgets. Only the tool `set_budget` changes them, after a yes

    /// Throws if this change no longer fits, such as when the budget isn't what the person saw.
    func check(_ change: BudgetChange) throws { _ = try read(change) }

    mutating func make(_ change: BudgetChange, key: String) throws {
        let (month, coins) = try read(change)
        budgets.removeAll { $0.category == change.category && $0.month == month.id }
        budgets.append(Budget(category: change.category, month: month.id, coins: coins, key: key))
        revision += 1
    }

    func wasMade(key: String) -> Bool { budgets.contains { $0.key == key } }

    private func read(_ change: BudgetChange) throws -> (Month, Int?) {
        guard categories.contains(change.category), let month = Month(name: change.month) else {
            throw Failure(problem: "There is no category \(change.category)")
        }
        guard change.was == words(budget(for: change.category, in: month)) else {
            throw Failure(problem: "The budget for \(change.category) has changed meanwhile. Nothing was done to it")
        }
        if change.new == noBudget { return (month, nil) }
        guard let coins = currency.amount(in: change.new) else { throw Failure(problem: "\(change.new) is not an amount") }
        return (month, coins)
    }

    private func words(_ coins: Int?) -> String { budgetWords(coins, currency) }

    // MARK: What agents see

    /// Without what was bought: a review needs only amounts.
    func page(_ month: Month) -> Page {
        Page(
            month: month.id, currency: currency.code, categories: categories,
            entries: purchases(in: month).map { Entry(category: $0.category, coins: $0.coins) },
            budgets: categories.compactMap { name in budget(for: name, in: month).map { Limit(category: name, coins: $0) } }
        )
    }

    /// The same review as the agent makes, for the screen.
    public func review(of month: Month) -> Review { summedUp(page(month), month) }
}

let noBudget = "no budget"
let noCategory = "No category"
func budgetWords(_ coins: Int?, _ currency: Currency) -> String { coins.map(currency.text) ?? noBudget }
