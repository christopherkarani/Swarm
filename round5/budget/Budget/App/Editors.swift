import BudgetKit
import Swarm
import SwarmApple
import SwiftUI

/// How this person writes 12.50.
private var decimalMark: Character { Locale.current.decimalSeparator?.first ?? "." }

private extension View {
    @ViewBuilder func typesAmount() -> some View {
        #if os(iOS)
        keyboardType(.decimalPad)
        #else
        self
        #endif
    }
}

/// Adds a purchase or refund, or changes one.
struct PurchaseEditor: View {
    let shelf: Shelf
    let old: Purchase?

    @Environment(\.dismiss) private var dismiss
    @State private var what: String
    @State private var amount: String
    @State private var isRefund: Bool
    @State private var date: Date
    @State private var category: String?
    @State private var suggestion: String?
    @State private var note: String?
    @State private var isThinking = false
    @State private var problem: String?

    init(shelf: Shelf, old: Purchase?) {
        self.shelf = shelf
        self.old = old
        _what = State(initialValue: old?.what ?? "")
        _amount = State(initialValue: old.flatMap { old in shelf.now?.currency.plain(abs(old.coins), decimal: decimalMark) } ?? "")
        _isRefund = State(initialValue: old?.isRefund ?? false)
        _date = State(initialValue: old.flatMap { Day.date($0.day) } ?? Date())
        _category = State(initialValue: old?.category)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What it was", text: $what)
                    TextField("Amount in \(shelf.now?.currency.code ?? "")", text: $amount).typesAmount()
                    Toggle("I got this back", isOn: $isRefund)
                    DatePicker("Day", selection: $date, displayedComponents: .date)
                }
                Section {
                    Picker("Category", selection: $category) {
                        Text("No category").tag(String?.none)
                        ForEach(shelf.now?.categories ?? [], id: \.self) { Text($0).tag(String?.some($0)) }
                    }
                    if let suggestion {
                        Button("Use \(suggestion)") {
                            category = suggestion
                            self.suggestion = nil
                        }
                    } else if shelf.now?.categories.isEmpty == false {
                        Button(isThinking ? "Thinking" : "Suggest a category") { suggest() }
                            .disabled(isThinking || what.allSatisfy(\.isWhitespace))
                    }
                    if let note { Text(note).foregroundStyle(.secondary) }
                }
                if let problem { Label(problem, systemImage: "exclamationmark.triangle") }
            }
            .navigationTitle(old == nil ? "New purchase" : "Purchase")
            .onChange(of: what) {
                suggestion = nil
                note = nil
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() } }
            }
        }
    }

    /// Only suggests. The person takes it with a tap, and saves it with another.
    private func suggest() {
        let asked = what
        isThinking = true
        note = nil
        Task {
            let found = try? await world.start(suggestCategory, String(asked.prefix(200))).output?.category
            isThinking = false
            guard asked == what else { return }
            suggestion = found
            if found == nil { note = "No suggestion" }
        }
    }

    private func save() {
        guard let coins = shelf.now?.currency.amount(in: amount, decimal: decimalMark), coins > 0 else {
            problem = "Give an amount above zero, such as 12\(decimalMark)50"
            return
        }
        let purchase = Purchase(id: old?.id ?? UUID(), what: what, day: Day.id(of: date), coins: isRefund ? -coins : coins, category: category)
        Task {
            problem = await shelf.change { try $0.save(purchase) }
            if problem == nil { dismiss() }
        }
    }
}

/// Categories, and their budgets in one month. Nothing here changes a budget: it makes a wish, and the agent asks for a yes.
struct BudgetEditor: View {
    let shelf: Shelf
    let month: Month
    let wish: (BudgetWish) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var amounts: [String: String]
    @State private var newCategory = ""
    @State private var problem: String?

    init(shelf: Shelf, month: Month, wish: @escaping (BudgetWish) -> Void) {
        self.shelf = shelf
        self.month = month
        self.wish = wish
        _amounts = State(initialValue: shelf.now.map { Self.amounts($0, month) } ?? [:])
    }

    private static func amounts(_ book: Book, _ month: Month) -> [String: String] {
        Dictionary(uniqueKeysWithValues: book.categories.compactMap { name in
            book.budget(for: name, in: month).map { (name, book.currency.plain($0, decimal: decimalMark)) }
        })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(shelf.now?.categories ?? [], id: \.self) { name in
                        HStack {
                            Text(name)
                            TextField("No budget", text: Binding { amounts[name] ?? "" } set: { amounts[name] = $0 })
                                .multilineTextAlignment(.trailing)
                                .typesAmount()
                                .accessibilityLabel("Budget for \(name)")
                        }
                        .swipeActions { Button("Delete", role: .destructive) { change { try $0.removeCategory(name) } } }
                    }
                    Button("Copy missing ones from \(month.moved(by: -1).name)") { copy() }
                } header: {
                    Text("\(month.name), in \(shelf.now?.currency.code ?? "")")
                } footer: {
                    Text("You are shown every change, and asked, before a budget is set.")
                }
                Section("New category") {
                    HStack {
                        TextField("Name", text: $newCategory)
                        Button("Add") {
                            let name = newCategory
                            change { try $0.addCategory(name) }
                        }
                        .buttonStyle(.borderless)
                    }
                }
                if let problem { Label(problem, systemImage: "exclamationmark.triangle") }
            }
            .navigationTitle("Budgets")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Next") { send() } }
            }
        }
    }

    private func change(_ body: @escaping @Sendable (inout Book) throws -> Void) {
        Task {
            problem = await shelf.change(body)
            if problem == nil { newCategory = "" }
        }
    }

    private func copy() {
        guard let now = shelf.now else { return }
        for (name, amount) in Self.amounts(now, month.moved(by: -1)) where (amounts[name] ?? "").isEmpty { amounts[name] = amount }
    }

    private func send() {
        guard let now = shelf.now else { return }
        var items: [WishItem] = []
        for name in now.categories {
            let typed = (amounts[name] ?? "").trimmingCharacters(in: .whitespaces)
            let coins = now.currency.amount(in: typed, decimal: decimalMark)
            guard typed.isEmpty || coins != nil else {
                problem = "The budget for \(name) isn't an amount"
                return
            }
            if coins != now.budget(for: name, in: month) { items.append(WishItem(category: name, coins: coins)) }
        }
        if !items.isEmpty { wish(BudgetWish(month: month.id, revision: now.revision, items: items)) }
        dismiss()
    }
}
