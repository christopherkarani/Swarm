import BudgetKit
import Swarm
import SwarmApple
import SwiftUI

struct MainView: View {
    @State private var model = BookModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView {
            ReviewView(model: model).tabItem { Label("Review", systemImage: "chart.pie") }
            PurchasesView(model: model).tabItem { Label("Purchases", systemImage: "cart") }
            BudgetsView(model: model).tabItem { Label("Budgets", systemImage: "slider.horizontal.3") }
        }
        .task { await model.load() }
        .onChange(of: scenePhase) {
            if scenePhase == .active { Task { await model.load() } }
        }
        .problemAlert(model)
    }
}

/// Goes from month to month.
struct MonthRow: View {
    let model: BookModel

    var body: some View {
        HStack {
            Button("Month before", systemImage: "chevron.left") { model.month = Day.month(model.month, plus: -1) }
            Spacer()
            Text(Day.name(ofMonth: model.month)).font(.headline)
            Spacer()
            Button("Month after", systemImage: "chevron.right") { model.month = Day.month(model.month, plus: 1) }
        }
        .labelStyle(.iconOnly)
        // Otherwise a tap anywhere in the row presses both.
        .buttonStyle(.borderless)
    }
}

// The review

struct ReviewView: View {
    let model: BookModel
    @State private var review = LiveRun(budgetReview, in: world)

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    MonthRow(model: model)
                    Button("Start my review", systemImage: "play.fill") {
                        review.start(ReviewRequest(month: model.month, revision: model.book?.revision ?? 0))
                    }
                    .disabled(review.isBusy || model.book == nil)
                }
                Section {
                    RunStatus(review) { ReviewResult(review: $0, isOld: $0.revision != model.book?.revision) }
                }
                Section {
                    Text("Say “Start my budget review in Budget” to Siri. For the Action button, open Settings, choose Action Button, then Shortcut, then Budget review.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Review")
        }
    }
}

struct ReviewResult: View {
    let review: Review
    let isOld: Bool

    private func money(_ cents: Int) -> String { Money.text(cents, review.currency) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if isOld { Text("Your book has changed since. Start it again.").font(.footnote).foregroundStyle(.secondary) }
            Text(Day.name(ofMonth: review.month)).font(.headline)
            if review.purchases == 0 {
                Text("No purchases yet")
            } else {
                LabeledContent("Spent", value: money(review.spent))
            }
            ForEach(review.lines, id: \.category) { line in
                LabeledContent {
                    if let left = line.left {
                        Text(left < 0 ? "\(money(-left)) over" : "\(money(left)) left").foregroundStyle(left < 0 ? Color.red : Color.primary)
                    } else {
                        Text("No budget").foregroundStyle(.secondary)
                    }
                } label: {
                    Text(line.category)
                    if let budget = line.budget { Text("\(money(line.spent)) of \(money(budget))") } else { Text("\(money(line.spent)) spent") }
                }
            }
            if review.unsorted > 0 { LabeledContent("No category (\(review.unsorted))", value: money(review.unsortedSpent)) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// Purchases

struct PurchasesView: View {
    let model: BookModel
    @State private var edited: Purchase?
    @State private var suggestions = LiveRun(suggestCategories, in: world)

    private var purchases: [Purchase] { model.book?.purchases(in: model.month) ?? [] }
    private var canSuggest: Bool { model.book?.categories.isEmpty == false && purchases.contains { $0.category == nil } }

    var body: some View {
        NavigationStack {
            List {
                Section { MonthRow(model: model) }
                if canSuggest {
                    Section("Without a category") {
                        Button("Suggest categories", systemImage: "sparkles") { suggestions.start(model.month) }.disabled(suggestions.isBusy)
                        RunStatus(suggestions) { SuggestionList(model: model, suggestions: $0) }
                    }
                }
                Section {
                    if purchases.isEmpty { Text("No purchases in this month").foregroundStyle(.secondary) }
                    ForEach(purchases) { purchase in
                        Button { edited = purchase } label: { PurchaseRow(purchase: purchase, currency: model.book?.currency ?? "") }
                            .buttonStyle(.plain)
                    }
                    .onDelete { rows in
                        let ids = rows.map { purchases[$0].id }
                        Task { await model.change { book in for id in ids { book.deletePurchase(id) } } }
                    }
                }
            }
            .navigationTitle("Purchases")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add", systemImage: "plus") { edited = Purchase(id: UUID().uuidString, day: newDay, what: "", cents: 0, category: nil) }
                        .disabled(model.book == nil)
                }
            }
            .sheet(item: $edited) { PurchaseForm(model: model, purchase: $0) }
        }
    }

    /// Today, or the first day of another month that is looked at.
    private var newDay: String {
        let today = Day.text(Date())
        return today.hasPrefix(model.month) ? today : model.month + "-01"
    }
}

struct PurchaseRow: View {
    let purchase: Purchase
    let currency: String

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text(purchase.what)
                Text("\(purchase.day), \(purchase.category ?? "no category")").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing) {
                Text(Money.text(purchase.cents, currency)).monospacedDigit()
                if purchase.cents < 0 { Text("Refund").font(.caption).foregroundStyle(.secondary) }
            }
        }
        .contentShape(Rectangle())
    }
}

/// What the model suggested. Each one counts only when the person takes it.
struct SuggestionList: View {
    let model: BookModel
    let suggestions: [Suggestion]

    private struct Row: Identifiable {
        var id: String
        var what: String
        var suggestion: Suggestion
    }

    /// Without those that were taken, deleted or given a category meanwhile.
    private var open: [Row] {
        suggestions.compactMap { suggestion in
            guard let purchase = model.book?.purchases.first(where: { $0.id == suggestion.purchase }), purchase.category == nil else { return nil }
            return Row(id: purchase.id, what: purchase.what, suggestion: suggestion)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if open.isEmpty { Text("Nothing more to suggest. Tap a purchase to choose its category.").foregroundStyle(.secondary) }
            ForEach(open) { row in
                HStack {
                    VStack(alignment: .leading) {
                        Text(row.what)
                        Text(row.suggestion.category).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Use") { take([row.suggestion]) }
                }
            }
            if open.count > 1 { Button("Use all") { take(open.map(\.suggestion)) } }
        }
        .buttonStyle(.borderless)
    }

    private func take(_ taken: [Suggestion]) {
        Task { await model.change { book in for one in taken { try book.sort(one.purchase, into: one.category) } } }
    }
}

struct PurchaseForm: View {
    let model: BookModel
    let purchase: Purchase
    @State private var what: String
    @State private var amount: String
    @State private var isRefund: Bool
    @State private var date: Date
    @State private var category: String?
    @State private var isSaving = false
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    init(model: BookModel, purchase: Purchase) {
        self.model = model
        self.purchase = purchase
        _what = State(initialValue: purchase.what)
        _amount = State(initialValue: purchase.cents == 0 ? "" : Money.plain(abs(purchase.cents)))
        _isRefund = State(initialValue: purchase.cents < 0)
        _date = State(initialValue: Day.date(purchase.day) ?? Date())
        _category = State(initialValue: purchase.category)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                TextField("What it was", text: $what)
                HStack {
                    TextField("Amount", text: $amount).amountKeyboard()
                    Text(model.book?.currency ?? "").foregroundStyle(.secondary)
                }
                Toggle("This is a refund", isOn: $isRefund)
                DatePicker("Day", selection: $date, displayedComponents: .date)
                Section {
                    Picker("Category", selection: $category) {
                        Text("None").tag(String?.none)
                        ForEach(model.book?.categories ?? [], id: \.self) { Text($0).tag(Optional($0)) }
                    }
                } footer: {
                    if model.book?.categories.isEmpty == true { Text("You can add categories under Budgets.") }
                }
            }
            .navigationTitle(purchase.what.isEmpty ? "New purchase" : "Purchase")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(isSaving || what.isEmpty || amount.isEmpty) }
            }
        }
    }

    private func save() {
        let id = purchase.id, day = Day.text(date), what = what, amount = amount, isRefund = isRefund, category = category
        isSaving = true
        Task {
            problem = await model.failure(changing: { book in
                let cents = try Money.cents(amount)
                try book.save(Purchase(id: id, day: day, what: what, cents: isRefund ? -cents : cents, category: category))
            })
            isSaving = false
            guard problem == nil else { return }
            model.month = String(day.prefix(7))
            dismiss()
        }
    }
}

// Budgets

struct BudgetsView: View {
    let model: BookModel
    @State private var budgets = LiveRun(setBudgets, in: world)
    /// What was typed for a category and isn't saved yet.
    @State private var typed: [String: String] = [:]
    @State private var newCategory = ""

    private var categories: [String] { model.book?.categories ?? [] }
    private var isEmpty: Bool { model.book.map { $0.purchases.isEmpty && $0.budgets.isEmpty } ?? false }

    var body: some View {
        NavigationStack {
            Form {
                Section { MonthRow(model: model) }.disabled(budgets.isOpen)
                Section {
                    ForEach(categories, id: \.self) { category in
                        LabeledContent(category) {
                            HStack {
                                TextField("No budget", text: amount(category)).multilineTextAlignment(.trailing).amountKeyboard()
                                Text(model.book?.currency ?? "").foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { rows in
                        let names = rows.map { categories[$0] }
                        Task { await model.change { book in for name in names { try book.deleteCategory(name) } } }
                    }
                    if !earlier.isEmpty {
                        Button("Take over from \(Day.name(ofMonth: Day.month(model.month, plus: -1)))") { typed.merge(earlier) { mine, _ in mine } }
                    }
                    Button("Save budgets") { save() }.disabled(typed.isEmpty)
                } header: {
                    Text("Budget for each category")
                } footer: {
                    Text("You see every change before it is made. Leave an amount empty for no budget.")
                }
                .disabled(budgets.isOpen)
                Section {
                    RunStatus(budgets) { count in Text(count == 0 ? "Nothing to change" : count == 1 ? "1 budget changed" : "\(count) budgets changed") }
                }
                Section("New category") {
                    TextField("Name", text: $newCategory).onSubmit { add() }
                    Button("Add") { add() }.disabled(newCategory.isEmpty)
                }
                if isEmpty {
                    Section("Currency") {
                        Picker("Currency", selection: currency) { ForEach(currencies, id: \.self) { Text($0).tag($0) } }
                    }
                }
            }
            .navigationTitle("Budgets")
        }
        // What was open when the app last closed goes on.
        .task { budgets.carryOn() }
        .onChange(of: budgets.stage) {
            if case .done = budgets.phase { typed = [:] }
            Task { await model.load() }
        }
        .onChange(of: model.month) { typed = [:] }
    }

    private func amount(_ category: String) -> Binding<String> {
        Binding {
            typed[category] ?? model.book?.budget(model.month, category).map(Money.plain) ?? ""
        } set: {
            typed[category] = $0
        }
    }

    /// Last month's budgets for categories that have none in this one.
    private var earlier: [String: String] {
        guard let book = model.book else { return [:] }
        let before = Day.month(model.month, plus: -1)
        var found: [String: String] = [:]
        for category in book.categories where book.budget(model.month, category) == nil && typed[category] == nil {
            found[category] = book.budget(before, category).map(Money.plain)
        }
        return found
    }

    private func save() {
        // In the order of the book, so that the same wishes are the same run.
        let wishes = categories.compactMap { name in typed[name].map { BudgetWish(category: name, amount: $0) } }
        budgets.start(BudgetPlan(month: model.month, budgets: wishes))
    }

    private func add() {
        let name = newCategory
        Task { if await model.change({ try $0.addCategory(name) }) { newCategory = "" } }
    }

    private var currency: Binding<String> {
        Binding { model.book?.currency ?? "" } set: { code in Task { await model.change { try $0.setCurrency(code) } } }
    }

    /// Those with cents.
    private var currencies: [String] {
        let known = ["AUD", "BRL", "CAD", "CHF", "CZK", "DKK", "EUR", "GBP", "INR", "KES", "MXN", "NOK", "NZD", "PLN", "SEK", "USD", "ZAR"]
        guard let mine = model.book?.currency, !known.contains(mine) else { return known }
        return [mine] + known
    }
}

// Shared

extension View {
    func problemAlert(_ model: BookModel) -> some View { modifier(ProblemAlert(model: model)) }

    func amountKeyboard() -> some View {
        #if os(iOS)
        keyboardType(.decimalPad)
        #else
        self
        #endif
    }
}

struct ProblemAlert: ViewModifier {
    let model: BookModel

    func body(content: Content) -> some View {
        content.alert(
            "That didn't work", isPresented: Binding { model.problem != nil } set: { if !$0 { model.problem = nil } },
            presenting: model.problem
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { problem in
            Text(problem)
        }
    }
}
