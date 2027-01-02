import Foundation
import Swarm

@Generable public struct Spending {
    public var id: String
    /// Such as 2027-01-31.
    public var day: String
    /// What it was for, or where.
    public var what: String
    /// Nil until someone sorts it.
    public var category: String?
    /// In the smallest unit of the currency. A refund is negative.
    public var amount: Int
}

/// What may be spent on one thing in a month.
@Generable public struct Budget {
    public var category: String
    public var amount: Int
}

/// What is known on one day: the budgets, and what was spent in this month and the last.
@Generable public struct Book {
    public var today: String
    /// Such as EUR.
    public var currency: String
    public var budgets: [Budget]
    public var spendings: [Spending]
}

/// One category in a review.
@Generable public struct Line {
    public var category: String
    public var spent: Int
    /// Nil when this category has no budget.
    public var budget: Int?
    public var left: Int?
}

/// Budget that one category can spare for another.
@Generable public struct Idea {
    public var from: String
    public var to: String
    public var amount: Int
}

@Generable public struct Review {
    /// Such as January.
    public var month: String
    public var currency: String
    public var spent: Int
    public var budget: Int
    public var unsorted: Int
    /// Those over their budget come first, then by what was spent.
    public var lines: [Line]
    public var idea: Idea?
    /// The review in a few sentences, to be heard.
    public var spoken: String
}

private let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]

private func numbers(_ day: String) -> (year: Int, month: Int, day: Int) {
    let parts = day.split(separator: "-").compactMap { Int($0) }
    return parts.count == 3 && (1 ... 12).contains(parts[1]) ? (parts[0], parts[1], parts[2]) : (1970, 1, 1)
}

func length(year: Int, month: Int) -> Int {
    month == 2 ? (year % 4 == 0 && year % 100 != 0 || year % 400 == 0 ? 29 : 28) : [4, 6, 9, 11].contains(month) ? 30 : 31
}

/// The first seven letters of every day in the month before.
func monthBefore(_ day: String) -> String {
    let now = numbers(day), year = now.month == 1 ? now.year - 1 : now.year, month = now.month == 1 ? 12 : now.month - 1
    return String(format: "%04d-%02d", year, month)
}

private func list(_ parts: [String]) -> String {
    parts.count < 2 ? parts.joined() : parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1]
}

/// Every sum in the app and everything Siri says about them is worked out here.
public func review(_ book: Book) -> Review {
    let now = numbers(book.today), month = months[now.month - 1]
    func say(_ amount: Int) -> String { money(amount, book.currency) }
    let these = book.spendings.filter { $0.day.hasPrefix(book.today.prefix(7)) }
    let spent = these.reduce(0) { $0 + $1.amount }, budget = book.budgets.reduce(0) { $0 + $1.amount }
    let unsorted = these.filter { $0.category == nil }.reduce(0) { $0 + $1.amount }

    var spentOn: [String: Int] = [:]
    for one in these { if let category = one.category { spentOn[category, default: 0] += one.amount } }
    let budgets = Dictionary(book.budgets.map { ($0.category, $0.amount) }) { $1 }
    let lines = Set(spentOn.keys).union(budgets.keys).map { category in
        let spent = spentOn[category] ?? 0
        return Line(category: category, spent: spent, budget: budgets[category], left: budgets[category].map { $0 - spent })
    }.sorted {
        let a = min($0.left ?? 0, 0), b = min($1.left ?? 0, 0)
        return a != b ? a < b : $0.spent != $1.spent ? $0.spent > $1.spent : $0.category < $1.category
    }

    let over = lines.filter { ($0.left ?? 0) < 0 }
    var idea: Idea?
    if let worst = over.first, let missing = worst.left, let spare = lines.filter({ ($0.left ?? 0) >= -missing }).max(by: { ($0.left ?? 0) < ($1.left ?? 0) }) {
        idea = Idea(from: spare.category, to: worst.category, amount: -missing)
    }

    var words: [String] = []
    if these.isEmpty {
        words.append("Nothing is written down for \(month) yet." + (budget > 0 ? " Your budget is \(say(budget))." : " You haven't set a budget yet."))
    } else if budget == 0 {
        words.append("You have spent \(say(spent)) in \(month) so far. You haven't set a budget yet.")
    } else {
        let days = length(year: now.year, month: now.month) - now.day
        let rest = days == 0 ? "on the last day of the month" : days == 1 ? "with 1 day to go" : "with \(days) days to go"
        let left = budget - spent
        words.append("In \(month) you have spent \(say(spent)) of your \(say(budget)) budget. " + (left < 0 ? "That is \(say(-left)) too much, \(rest)." : "\(say(left)) is left, \(rest)."))
    }
    if !over.isEmpty {
        let parts = over.prefix(3).map { "\($0.category) by \(say(-($0.left ?? 0)))" } + (over.count > 3 ? ["\(over.count - 3) more"] : [])
        words.append("Over budget: \(list(parts)).")
    }
    let most = lines.filter { $0.spent > 0 }.sorted { $0.spent != $1.spent ? $0.spent > $1.spent : $0.category < $1.category }.prefix(3)
    if !most.isEmpty { words.append("Most went to \(list(most.map { "\($0.category), \(say($0.spent))" }))." ) }
    let loose = lines.filter { $0.budget == nil }.reduce(0) { $0 + $1.spent }
    if loose != 0, budget > 0 { words.append("\(say(loose)) went to categories without a budget.") }
    if these.contains(where: { $0.category == nil }) { words.append("\(say(unsorted)) isn't sorted into a category yet.") }
    if let idea { words.append("\(idea.from) has enough left to cover \(idea.to).") }
    // In the first week this month says little. Budgets may have changed since, so only the sum is told.
    let before = monthBefore(book.today), last = book.spendings.filter { $0.day.hasPrefix(before) }
    if now.day <= 7, !last.isEmpty { words.append("\(months[numbers(before + "-01").month - 1]) ended at \(say(last.reduce(0) { $0 + $1.amount })).") }

    return Review(month: month, currency: book.currency, spent: spent, budget: budget, unsorted: unsorted, lines: lines, idea: idea, spoken: words.joined(separator: " "))
}
