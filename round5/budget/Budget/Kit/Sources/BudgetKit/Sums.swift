import Swarm

// Ordinary functions: the sums, the words, and the limits of what a model may say.

func reviewed(_ page: Page) throws -> Review {
    guard let month = Month(page.month) else { throw Failure(problem: "There is no month \(page.month)") }
    return summedUp(page, month)
}

func budgetChanges(_ wish: BudgetWish, _ page: Page) throws -> [BudgetChange] {
    guard let month = Month(page.month) else { throw Failure(problem: "There is no month \(page.month)") }
    let currency = Currency(page.currency)
    guard Set(wish.items.map(\.category)).count == wish.items.count else { throw Failure(problem: "A category is there twice") }
    return try wish.items.compactMap { item in
        guard page.categories.contains(item.category) else { throw Failure(problem: "There is no category \(item.category)") }
        if let coins = item.coins, !(0 ... Currency.most).contains(coins) { throw Failure(problem: "A budget for \(item.category) is zero or more") }
        let old = page.budgets.first { $0.category == item.category }?.coins
        guard old != item.coins else { return nil }
        return BudgetChange(category: item.category, month: month.name, was: budgetWords(old, currency), new: budgetWords(item.coins, currency))
    }
}

/// A suggestion counts only if it is one of the person's own categories.
func known(_ pick: Pick?, _ categories: [String]) -> Suggestion {
    guard let name = pick?.category else { return Suggestion(category: nil) }
    return Suggestion(category: categories.first { $0 == name } ?? categories.first { $0.lowercased() == name.lowercased() })
}

func summedUp(_ page: Page, _ month: Month) -> Review {
    let currency = Currency(page.currency)
    var spent: [String: Int] = [:], loose = 0
    for entry in page.entries {
        if let category = entry.category { spent[category, default: 0] += entry.coins } else { loose += entry.coins }
    }
    let budgets = Dictionary(page.budgets.map { ($0.category, $0.coins) }) { first, _ in first }
    var lines = page.categories.filter { spent[$0] != nil || budgets[$0] != nil }.map { name in
        let used = spent[name] ?? 0
        return ReviewLine(category: name, spent: used, budget: budgets[name], left: budgets[name].map { $0 - used })
    }
    // The most urgent first: what is over, then what is nearly used up, then what has no budget.
    lines.sort { a, b in
        switch (a.left, b.left) {
        case (let a?, let b?): a < b
        case (_?, nil): true
        case (nil, _?): false
        case (nil, nil): a.spent > b.spent
        }
    }
    if page.entries.contains(where: { $0.category == nil }) { lines.append(ReviewLine(category: noCategory, spent: loose, budget: nil, left: nil)) }

    let all = page.entries.reduce(0) { $0 + $1.coins }
    let budget = page.budgets.isEmpty ? nil : page.budgets.reduce(0) { $0 + $1.coins }
    let left = budget == nil ? nil : lines.compactMap(\.left).reduce(0, +)
    let (short, spoken) = words(month, currency, all, budget, left, lines, isEmpty: page.entries.isEmpty && page.budgets.isEmpty)
    return Review(month: month.name, currency: page.currency, spent: all, budget: budget, left: left, lines: lines, spoken: spoken, short: short)
}

private func words(_ month: Month, _ currency: Currency, _ spent: Int, _ budget: Int?, _ left: Int?, _ lines: [ReviewLine], isEmpty: Bool) -> (short: String, spoken: String) {
    if isEmpty {
        let text = "There is nothing for \(month.name) yet. You can add purchases and budgets in the app."
        return (text, text)
    }
    let first = spent > 0 ? "In \(month.name) you spent \(currency.text(spent))."
        : spent < 0 ? "In \(month.name) you got back \(currency.text(-spent)) more than you spent."
        : "In \(month.name) you spent nothing in total."
    var parts = [first], short = first
    if let budget, let left {
        let total = left < 0 ? "All budgets together are over by \(currency.text(-left))."
            : "\(currency.text(left)) is left of \(currency.text(budget)) in budgets."
        parts.append(total)
        short += " " + total

        let over = lines.filter { ($0.left ?? 0) < 0 }
        parts.append(over.isEmpty ? "Nothing is over budget." : "Over budget: " + listed(over.map { "\($0.category) by \(currency.text(-$0.left!))" }) + ".")
        let used = lines.filter { $0.left == 0 }
        if !used.isEmpty { parts.append("Used up exactly: " + listed(used.map(\.category)) + ".") }
        let open = lines.filter { ($0.left ?? 0) > 0 }
        if !open.isEmpty {
            // Nobody listens to twenty amounts. The rest is on the screen.
            var said = open.prefix(6).map { "\($0.category) \(currency.text($0.left!))" }
            if open.count > 6 { said.append("\(open.count - 6) more in the app") }
            parts.append("Left: " + listed(said) + ".")
        }
    } else {
        parts.append("There are no budgets for this month.")
    }
    let free = lines.filter { $0.budget == nil && $0.spent != 0 }
    if !free.isEmpty {
        var said = free.prefix(6).map { "\($0.category) \($0.spent < 0 ? "\(currency.text(-$0.spent)) back" : currency.text($0.spent))" }
        if free.count > 6 { said.append("\(free.count - 6) more in the app") }
        parts.append("Without a budget: " + listed(said) + ".")
    }
    return (short, parts.joined(separator: " "))
}

private func listed(_ parts: [String]) -> String {
    parts.count < 2 ? parts.joined() : parts.dropLast().joined(separator: ", ") + " and " + parts.last!
}

extension Review {
    public func text(_ coins: Int) -> String { Currency(currency).text(coins) }

    /// Such as "€12.40 over", for the screen.
    public func state(_ line: ReviewLine) -> String {
        guard let left = line.left else { return line.spent < 0 ? "\(text(-line.spent)) back, no budget" : "\(text(line.spent)) spent, no budget" }
        return left < 0 ? "\(text(-left)) over" : left == 0 ? "Used up" : "\(text(left)) left"
    }
}
