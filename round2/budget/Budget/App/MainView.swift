import AppIntents
import BudgetKit
import Observation
import Swarm
import SwarmApple
import SwiftUI
import UniformTypeIdentifiers

/// What the screen shows of the book.
@Observable @MainActor final class Shown {
    private(set) var book: Book?
    private(set) var spendings: [Spending] = []
    private(set) var problem: String?
    /// Such as while the phone is locked.
    private(set) var unreadable: String?

    func refresh() async {
        do {
            book = try await keeper.book()
            spendings = try await keeper.spendings()
            unreadable = nil
        } catch { unreadable = "\(error)" }
    }

    func change(_ body: @escaping @Sendable () async throws -> Void) {
        Task {
            do { try await body(); problem = nil } catch { problem = "\(error)" }
            await refresh()
        }
    }
}

struct MainView: View {
    @State private var shown = Shown()
    @State private var change = LiveRun(changeBudget, in: world)
    @State private var sort = LiveRun(sortSpending, in: world)
    @State private var log = LiveRun(logSpending, in: world)
    @State private var isAdding = false
    @State private var isDeleting = false
    @State private var category = ""
    @State private var amount = ""
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            Form {
                if let problem = shown.unreadable ?? shown.problem { Label(problem, systemImage: "exclamationmark.triangle") }
                if let book = shown.book {
                    let result = review(book)
                    Section { ReviewLines(review: result) }
                    if let idea = result.idea {
                        Section {
                            Button("Move \(money(idea.amount, book.currency)) a month from \(idea.from) to \(idea.to)") { change.start(wishes(idea, book)) }
                                .disabled(change.isBusy)
                        }
                    }
                    budget(book)
                    purchases(book)
                    voice
                    Section {
                        Button("Delete everything", role: .destructive) { isDeleting = true }
                    } footer: {
                        Text("Your spending stays on this device. It isn't in backups either, so it is gone if you lose the device or delete the app.")
                    }
                }
            }
            .navigationTitle("Budget")
            .toolbar { Button("Add spending", systemImage: "plus") { isAdding = true } }
        }
        .sheet(isPresented: $isAdding, onDismiss: refresh) { if let book = shown.book { AddView(book: book, all: shown.spendings).coveredWhenAway() } }
        .confirmationDialog("Delete all spending and budgets?", isPresented: $isDeleting, titleVisibility: .visible) {
            Button("Delete everything", role: .destructive) { shown.change { try await deleteEverything() } }
        }
        .task {
            await shown.refresh()
            // What was open when the app last closed, also what Siri began.
            change.carryOn()
            sort.carryOn()
            log.carryOn()
        }
        .onChange(of: phase) { if phase == .active { refresh() } }
        .onChange(of: change.isBusy) { refresh() }
        .onChange(of: sort.isBusy) { refresh() }
        .onChange(of: log.isBusy) { refresh() }
    }

    private func refresh() { Task { await shown.refresh() } }

    private func budget(_ book: Book) -> some View {
        Section("Monthly budget") {
            ForEach(book.budgets, id: \.category) { one in
                Button {
                    category = one.category
                    amount = ""
                } label: { LabeledContent(one.category, value: money(one.amount, book.currency)) }
                    .tint(.primary)
                    .accessibilityHint("Changes this budget")
            }
            TextField("Category, such as Groceries", text: $category)
            TextField("Amount a month, 0 for none", text: $amount).decimalKeys()
            Button(typed(amount, book.currency).map { "Set \(category) to \(money($0, book.currency))" } ?? "Set this budget") {
                guard let amount = typed(amount, book.currency) else { return }
                change.start([Wish(category: category, amount: number(amount, book.currency))])
                self.amount = ""
            }
            .disabled(change.isBusy || category.isEmpty || (typed(amount, book.currency) ?? -1) < 0)
            Outcome(run: change)
            if book.budgets.isEmpty, shown.spendings.isEmpty {
                Picker("Currency", selection: Binding { book.currency } set: { new in shown.change { try await keeper.use(new) } }) {
                    ForEach(Set(Locale.commonISOCurrencyCodes + [book.currency]).sorted(), id: \.self) { Text($0) }
                }
            }
        }
    }

    private func purchases(_ book: Book) -> some View {
        Section("Purchases") {
            if book.spendings.contains(where: { $0.category == nil }), !categories(book).isEmpty {
                if let problem = OnDevice().problem {
                    Text("Choose a category for each purchase. \(problem).").font(.caption).foregroundStyle(.secondary)
                } else {
                    Button("Suggest categories") { sort.start(Nothing()) }.disabled(sort.isBusy)
                }
            }
            Outcome(run: sort)
            if shown.spendings.isEmpty { Text("Add what you spent, or import your bank's CSV file.").foregroundStyle(.secondary) }
            ForEach(shown.spendings, id: \.id) { one in
                VStack(alignment: .leading) {
                    LabeledContent(one.what, value: money(one.amount, book.currency))
                    HStack {
                        Text(one.day)
                        Spacer()
                        Menu(one.category ?? "Choose a category") {
                            ForEach(categories(book), id: \.self) { name in
                                Button(name) { shown.change { try await keeper.sort(one.id, into: name) } }
                            }
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                .swipeActions { Button("Delete", role: .destructive) { shown.change { try await keeper.remove(one.id) } } }
            }
        }
    }

    @ViewBuilder private var voice: some View {
        #if os(iOS)
        Section("Siri and the Action button") {
            SiriTipView(intent: BudgetReviewIntent())
            Text("For the Action button, open Settings, then Action Button, swipe to Shortcut, and choose Budget review. On a locked iPhone it asks you to unlock first.")
                .font(.callout)
            ShortcutsLink()
        }
        #endif
    }
}

/// How an agent is doing, with its question, in a form.
private struct Outcome<Input: Generable>: View {
    let run: LiveRun<Input, String>

    var body: some View {
        Group {
            if case .failed(let problem) = run.phase { Text(plain(problem)) } else { RunStatus(run) { Text($0) } }
        }
        // Otherwise a tap anywhere in a form's row presses its buttons.
        .buttonStyle(.borderless)
    }
}

private struct AddView: View {
    let book: Book
    let all: [Spending]
    @Environment(\.dismiss) private var dismiss
    @State private var amount = ""
    @State private var what = ""
    @State private var category: String?
    @State private var day = Date()
    @State private var problem: String?
    @State private var isChoosing = false
    @State private var csv: String?
    @State private var minusIsSpending: Bool?

    private var found: Import? {
        csv.map { Import(csv: $0, currency: book.currency, known: all, monthFirst: Self.monthFirst, minusIsSpending: minusIsSpending) }
    }

    /// Whether this phone writes the month before the day.
    private static var monthFirst: Bool {
        let order = DateFormatter.dateFormat(fromTemplate: "Md", options: 0, locale: .current) ?? "d/M"
        return (order.firstIndex(of: "M") ?? order.startIndex) < (order.firstIndex(of: "d") ?? order.endIndex)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let problem { Label(problem, systemImage: "exclamationmark.triangle") }
                Section("One purchase") {
                    TextField("Amount", text: $amount).decimalKeys()
                    TextField("What for, or where", text: $what)
                    Picker("Category", selection: $category) {
                        Text("As last time").tag(String?.none)
                        ForEach(categories(book), id: \.self) { Text($0).tag(String?.some($0)) }
                    }
                    DatePicker("Day", selection: $day, in: ...Date(), displayedComponents: .date)
                    Button(typed(amount, book.currency).map { "Add \(money($0, book.currency))" } ?? "Add") {
                        guard let amount = typed(amount, book.currency) else { return }
                        save([Spending(id: UUID().uuidString, day: Keeper.day(day), what: what.trimmingCharacters(in: .whitespacesAndNewlines), category: category, amount: amount)])
                    }
                    .disabled((typed(amount, book.currency) ?? 0) == 0 || what.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Section("From your bank") {
                    Button("Choose a CSV file") { isChoosing = true }
                    if let found { preview(found) }
                }
            }
            .navigationTitle("Add spending")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.commaSeparatedText, .tabSeparatedText, .plainText]) { read($0) }
    }

    @ViewBuilder private func preview(_ found: Import) -> some View {
        if let problem = found.problem {
            Text(problem)
        } else {
            LabeledContent("\(found.spendings.count) purchases", value: money(found.total, book.currency))
            Toggle("Amounts with a minus are spending", isOn: Binding { found.minusIsSpending } set: { minusIsSpending = $0 })
            DisclosureGroup("What will be added") {
                ForEach(found.spendings, id: \.id) { one in LabeledContent("\(one.day)  \(one.what)", value: money(one.amount, book.currency)) }
            }
            if !found.leftOut.isEmpty {
                DisclosureGroup("\(found.leftOut.count) lines left out") {
                    ForEach(Array(found.leftOut.enumerated()), id: \.offset) { Text($0.element).font(.caption) }
                }
            }
            Button("Add these") { save(found.spendings) }.disabled(found.spendings.isEmpty)
        }
    }

    private func read(_ chosen: Result<URL, any Error>) {
        do {
            let file = try chosen.get(), isOpen = file.startAccessingSecurityScopedResource()
            defer { if isOpen { file.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: file)
            // Many banks still write files in the old Windows letters.
            csv = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252)
            minusIsSpending = nil
            problem = csv == nil ? "This file can't be read" : nil
        } catch { problem = error.localizedDescription }
    }

    private func save(_ new: [Spending]) {
        Task {
            do { try await keeper.add(new); dismiss() } catch { problem = "\(error)" }
        }
    }
}

extension View {
    @ViewBuilder fileprivate func decimalKeys() -> some View {
        #if os(iOS)
        keyboardType(.decimalPad)
        #else
        self
        #endif
    }
}
