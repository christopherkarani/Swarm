import Foundation
import Swarm

// Tools

/// One month of the book.
@Generable public struct MonthBook {
    /// Such as 2027-01.
    public var month: String
    public var revision: Int
    public var currency: String
    public var categories: [String]
    public var purchases: [Purchase]
    public var budgets: [MonthBudget]
}

/// One budget that changes, as the person reads it in the question.
@Generable public struct BudgetChange {
    public var category: String
    public var month: String
    /// Such as 300.00 EUR, or "no budget".
    public var from: String
    public var to: String
}

public let readMonth = Tool<String, MonthBook>("read_month", "Reads one month of your book.", does: .reads, sends: .nowhere, resultMayReach: .nowhere)
public let changeBudget = Tool<BudgetChange, Nothing>("change_budget", "Changes a budget.", does: .changes, sends: .nowhere)

// The review. No model takes part in it.

/// What to review. With the revision, a review that was cut off is only carried on while the book is still the same.
@Generable public struct ReviewRequest {
    /// Such as 2027-01.
    public var month: String
    public var revision: Int
}

@Generable public struct ReviewLine {
    public var category: String
    public var spent: Int
    /// Nil when it has no budget this month.
    public var budget: Int?
}

extension ReviewLine {
    /// Below zero when more was spent than planned.
    public var left: Int? { budget.map { $0 - spent } }
}

@Generable public struct Review {
    public var month: String
    public var revision: Int
    public var currency: String
    /// All purchases less all refunds, also those without a category.
    public var spent: Int
    public var purchases: Int
    public var lines: [ReviewLine]
    /// Purchases without a category.
    public var unsorted: Int
    public var unsortedSpent: Int
    /// All of it in sentences, to be read out.
    public var spoken: String
}

public let budgetReview = #Agent("budget_review", "Says what you spent this month, what is left and where you are over.") { (request: ReviewRequest) in
    let book = try await readMonth(request.month)
    return reviewOfMonth(book)
}

func reviewOfMonth(_ book: MonthBook) -> Review {
    func sum(_ purchases: [Purchase]) -> Int { purchases.reduce(0) { $0 + $1.cents } }
    func money(_ cents: Int) -> String { Money.text(cents, book.currency) }

    let lines = book.categories.compactMap { category -> ReviewLine? in
        let purchases = book.purchases.filter { $0.category == category }
        let budget = book.budgets.first { $0.category == category }?.cents
        return purchases.isEmpty && budget == nil ? nil : ReviewLine(category: category, spent: sum(purchases), budget: budget)
    }
    let unsorted = book.purchases.filter { $0.category == nil }
    let spent = sum(book.purchases), month = Day.name(ofMonth: book.month)

    var said: [String] = []
    if book.purchases.isEmpty {
        said.append("No purchases are written down for \(month) yet.")
    } else if spent < 0 {
        said.append("In \(month) you got back \(money(-spent)) more than you spent.")
    } else {
        said.append("In \(month) you spent \(money(spent)).")
    }
    for line in lines { if let left = line.left, left < 0 { said.append("\(line.category): \(money(-left)) over.") } }
    for line in lines { if let left = line.left, left >= 0 { said.append("\(line.category): \(money(left)) left.") } }
    for line in lines where line.budget == nil {
        said.append(line.spent < 0 ? "\(line.category): \(money(-line.spent)) back, with no budget." : "\(line.category): \(money(line.spent)) spent, with no budget.")
    }
    if !unsorted.isEmpty {
        let cents = sum(unsorted), what = unsorted.count == 1 ? "1 purchase has" : "\(unsorted.count) purchases have"
        said.append("\(what) no category: \(money(abs(cents)))\(cents < 0 ? " back" : "").")
    }
    return Review(
        month: book.month, revision: book.revision, currency: book.currency, spent: spent, purchases: book.purchases.count,
        lines: lines, unsorted: unsorted.count, unsortedSpent: sum(unsorted), spoken: said.joined(separator: " ")
    )
}

// Budgets. Every change is asked about first, all in one question.

@Generable public struct BudgetWish {
    public var category: String
    /// As it was typed, such as 300 or 300,50. Empty for no budget.
    public var amount: String
}

@Generable public struct BudgetPlan {
    /// Such as 2027-01.
    public var month: String
    public var budgets: [BudgetWish]
}

public let setBudgets = #Agent("set_budgets", "Changes the budgets of a month, after a yes.") { (plan: BudgetPlan) in
    let book = try await readMonth(plan.month)
    let changes = budgetChanges(plan, book)
    for change in changes {
        try await changeBudget(change)
    }
    return changes.count
}

let noBudget = "no budget"

/// Leaves out what is already so.
func budgetChanges(_ plan: BudgetPlan, _ book: MonthBook) throws -> [BudgetChange] {
    guard Day.isMonth(plan.month) else { throw Failure(problem: "There is no month \(plan.month)") }
    var seen: Set<String> = []
    return try plan.budgets.compactMap { wish in
        guard let category = matchingCategory(wish.category, book.categories) else { throw Failure(problem: "There is no category \(wish.category)") }
        guard seen.insert(category).inserted else { throw Failure(problem: "\(category) is there twice") }
        let isEmpty = wish.amount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let to = isEmpty ? noBudget : Money.text(try Money.cents(wish.amount), book.currency)
        let from = book.budgets.first { $0.category == category }.map { Money.text($0.cents, book.currency) } ?? noBudget
        return from == to ? nil : BudgetChange(category: category, month: plan.month, from: from, to: to)
    }
}

// Categories for purchases without one. The model only picks a name. Code decides whether that name is in the book, and the
// person whether to use it.

@Generable public struct Unsorted {
    public var purchase: String
    public var categories: [String]
}

@Generable public struct Guess {
    /// One of the given categories, written the same. Leave it out when none fits.
    public var category: String?
}

@Generable public struct Suggestion {
    /// The id of a purchase in the book.
    public var purchase: String
    public var category: String
}

public let suggestCategories = #Agent("suggest_categories", "Suggests categories for purchases without one.") { (month: String) in
    let book = try await readMonth(month)
    let purchases = purchasesToSort(book)
    let suggestions = try await collect(purchases, as: Suggestion.self) { purchase in
        let unsorted = Unsorted(purchase: purchase.what, categories: book.categories)
        let guess = try await attempt {
            return try await ask("Which of these categories fits this purchase? Leave it out when none clearly fits.", about: unsorted, as: Guess.self, by: .small)
        } otherwise: {
            return Guess(category: nil)
        }
        if let category = knownCategory(guess, book) {
            return Suggestion(purchase: purchase.id, category: category)
        }
        return nil
    }
    return suggestions
}

/// None when there is nothing to choose from, so that no model is asked.
func purchasesToSort(_ book: MonthBook) -> [Purchase] { book.categories.isEmpty ? [] : book.purchases.filter { $0.category == nil } }

func knownCategory(_ guess: Guess, _ book: MonthBook) -> String? { guess.category.flatMap { matchingCategory($0, book.categories) } }

// The code behind the tools. The app and the tests use the same.

extension World {
    public func providing(_ books: BookStore) -> World {
        providing(readMonth) { month in try await books.month(month) }
            .providing(changeBudget, happened: { change in
                // After a crash Swarm looks here first.
                try await books.read().budgetText(change.month, change.category) == change.to ? Nothing() : nil
            }) { change in
                try await books.change { book in
                    try change.check(book)
                    book.setBudget(change.month, change.category, try change.cents(book))
                }
                return Nothing()
            }
            .requiring(changeBudget) { change, _ in try change.check(try await books.read()) }
    }
}

extension BudgetChange {
    /// The person agreed to go from one amount to another. If it is another amount by now, that yes no longer counts.
    func check(_ book: Book) throws {
        guard book.categories.contains(category) else { throw Failure(problem: "There is no category \(category)") }
        guard book.budgetText(month, category) == from else { throw Failure(problem: "The budget for \(category) changed meanwhile. Nothing was replaced. Start again") }
        _ = try cents(book)
    }

    func cents(_ book: Book) throws -> Int? {
        if to == noBudget { return nil }
        guard to.hasSuffix(" " + book.currency) else { throw Failure(problem: "The book is now in \(book.currency)") }
        // "1,234.00" has both marks, and "300.00" has two decimals, so this is never in doubt.
        return try Money.cents(String(to.dropLast(book.currency.count + 1)))
    }
}
