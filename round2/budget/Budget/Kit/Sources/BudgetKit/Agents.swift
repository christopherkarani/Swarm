import Foundation
import Swarm

// MARK: What the agents can do

/// Never leaves the phone: a cloud model couldn't even be given it by mistake.
public let readBook = Tool<Nothing, Book>("read_book", "Looks at the spending and the budget.", does: .reads, sends: .nowhere, resultMayReach: .nowhere)
public let addSpending = Tool<Spending, Spending>("add_spending", "Writes down a purchase.", does: .changes, sends: .nowhere, resultMayReach: .nowhere)
public let setBudget = Tool<NewBudget, Nothing>("set_budget", "Sets a monthly budget.", does: .changes, sends: .nowhere)
public let sortPurchases = Tool<Filing, Nothing>("sort_purchases", "Puts purchases in a category.", does: .changes, sends: .nowhere)

// MARK: The review

public let budgetReview = #Agent("budget_review", "Says where this month's money went, against the budget.") { (_: Nothing) in
    let book = try await readBook()
    return review(book)
}

// MARK: Changing the budget

@Generable public struct Wish {
    /// Such as Groceries.
    public var category: String
    /// What may be spent on it in a month. 0 takes the budget away.
    public var amount: Double
}

/// What the person is asked to agree to, so every field is in their words.
@Generable public struct NewBudget {
    public var category: String
    public var from: String
    public var to: String
}

public let changeBudget = #Agent("change_budget", "Changes what may be spent in a month, after a yes.") { (wishes: [Wish]) in
    let book = try await readBook()
    let wrong = cannotChange(wishes, book)
    try require(wrong.isEmpty, wrong)
    let changes = newBudgets(wishes, book)
    for change in changes {
        try await setBudget(change)
    }
    return changedWords(changes)
}

let noBudget = "no budget"

/// The name as the person wrote it first, so that "groceries" is "Groceries".
func known(_ category: String, _ names: [String]) -> String {
    let category = category.trimmingCharacters(in: .whitespacesAndNewlines)
    return names.first { $0.lowercased() == category.lowercased() } ?? category.prefix(1).uppercased() + category.dropFirst()
}

public func categories(_ book: Book) -> [String] {
    var all = book.budgets.map(\.category)
    for category in book.spendings.compactMap(\.category) where !all.contains(category) { all.append(category) }
    return all
}

func cannotChange(_ wishes: [Wish], _ book: Book) -> String {
    var seen: Set<String> = []
    for wish in wishes {
        let name = known(wish.category, categories(book))
        if name.isEmpty { return "Say which category to change" }
        if !seen.insert(name).inserted { return "\(name) is there twice" }
        guard let amount = exact(wish.amount, book.currency), amount >= 0 else { return "That isn't an amount a budget can have" }
    }
    return wishes.isEmpty ? "Say which category to change" : ""
}

func budgetWords(_ amount: Int?, _ currency: String) -> String { amount.map { money($0, currency) } ?? noBudget }

/// Leaves out what is already so.
func newBudgets(_ wishes: [Wish], _ book: Book) -> [NewBudget] {
    wishes.compactMap { wish in
        let name = known(wish.category, categories(book)), now = book.budgets.first { $0.category == name }?.amount
        let amount = exact(wish.amount, book.currency) ?? 0
        let change = NewBudget(category: name, from: budgetWords(now, book.currency), to: budgetWords(amount == 0 ? nil : amount, book.currency))
        return change.from == change.to ? nil : change
    }
}

func changedWords(_ changes: [NewBudget]) -> String {
    if changes.isEmpty { return "Your budget is already like that." }
    return changes.map { $0.to == noBudget ? "\($0.category) has no budget any more." : "\($0.category) is now \($0.to) a month." }.joined(separator: " ")
}

/// What to ask ``changeBudget`` for, to follow an idea from a review.
public func wishes(_ idea: Idea, _ book: Book) -> [Wish] {
    func now(_ name: String) -> Int { book.budgets.first { $0.category == name }?.amount ?? 0 }
    return [
        Wish(category: idea.to, amount: number(now(idea.to) + idea.amount, book.currency)),
        Wish(category: idea.from, amount: number(now(idea.from) - idea.amount, book.currency)),
    ]
}

// MARK: Writing down a purchase

@Generable public struct Purchase {
    /// What it cost, such as 4.50.
    public var amount: Double
    /// What it was for, or where, such as Coffee.
    public var what: String
}

public let logSpending = #Agent("log_spending", "Writes down something that was bought.") { (purchase: Purchase) in
    let book = try await readBook()
    let wrong = cannotAdd(purchase, book)
    try require(wrong.isEmpty, wrong)
    let saved = try await addSpending(spending(purchase, book))
    return addedWords(saved, book)
}

func cannotAdd(_ purchase: Purchase, _ book: Book) -> String {
    guard let amount = exact(purchase.amount, book.currency), amount > 0 else { return "That isn't an amount that can be spent" }
    return purchase.what.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Say what it was for" : ""
}

func spending(_ purchase: Purchase, _ book: Book) -> Spending {
    Spending(id: "", day: book.today, what: purchase.what.trimmingCharacters(in: .whitespacesAndNewlines), category: nil, amount: exact(purchase.amount, book.currency) ?? 0)
}

/// `book` is from before the purchase.
func addedWords(_ saved: Spending, _ book: Book) -> String {
    let start = "Added \(money(saved.amount, book.currency)) for \(saved.what)"
    guard let category = saved.category else { return start + ". It isn't sorted into a category yet." }
    var after = book
    after.spendings.append(saved)
    guard let left = review(after).lines.first(where: { $0.category == category })?.left else { return start + " to \(category)." }
    return start + " to \(category). " + (left < 0 ? "That is \(money(-left, book.currency)) over its budget." : "\(money(left, book.currency)) is left there this month.")
}

// MARK: Sorting purchases

@Generable public struct ToSort {
    public var purchases: [String]
    public var categories: [String]
}

@Generable public struct Filing {
    /// One of the categories, exactly as written.
    public var category: String
    /// One of the purchases, exactly as written.
    public var purchase: String
}

/// The only place with a model. It sees names, never amounts, and its answer is checked and then asked about.
public let sortSpending = #Agent("sort_spending", "Suggests a category for purchases that have none.") { (_: Nothing) in
    let book = try await readBook()
    let open = toSort(book)
    if open.purchases.isEmpty { return "Everything is sorted." }
    if open.categories.isEmpty { return "Set a budget first, so there are categories to sort into." }
    let suggested = try await ask("Give each purchase the category that fits it best. Leave out a purchase when no category fits.", about: open, as: [Filing].self, by: .small)
    let fitting = checked(suggested, open)
    for filing in fitting {
        try await sortPurchases(filing)
    }
    return sortedWords(fitting.count)
}

func toSort(_ book: Book) -> ToSort {
    var names: [String] = []
    for one in book.spendings where one.category == nil && !names.contains(where: { $0.lowercased() == one.what.lowercased() }) { names.append(one.what) }
    return ToSort(purchases: Array(names.prefix(15)), categories: categories(book))
}

/// Only names that exist, and each purchase once.
func checked(_ suggested: [Filing], _ open: ToSort) -> [Filing] {
    open.purchases.compactMap { purchase in
        guard let found = suggested.first(where: { $0.purchase.lowercased() == purchase.lowercased() }),
              let category = open.categories.first(where: { $0.lowercased() == found.category.lowercased() }) else { return nil }
        return Filing(category: category, purchase: purchase)
    }
}

func sortedWords(_ count: Int) -> String {
    count == 0 ? "None of them clearly fits a category. Choose one yourself in the list." : count == 1 ? "1 name is sorted." : "\(count) names are sorted."
}

// MARK: When it ends without a result

/// Why an agent ended, as a person wants to read it.
public func plain(_ problem: String) -> String {
    if problem.contains(" said no to ") { return "Nothing was changed." }
    guard let end = problem.range(of: " failed: ") else { return problem }
    return String(problem[end.upperBound...])
}
