import AppIntents
import BudgetKit
import Observation
import Swarm
import SwarmApple
import SwiftUI

/// The book as the screen shows it.
@Observable @MainActor final class Shelf {
    private(set) var now: Book?
    var problem: String?

    func load() async {
        do {
            now = try await book.read()
            problem = nil
        } catch { problem = explained(error) }
    }

    /// Nil if it went well, or what to tell the person.
    func change(_ body: @escaping @Sendable (inout Book) throws -> Void) async -> String? {
        do {
            now = try await book.change(body)
            return nil
        } catch { return explained(error) }
    }
}

struct MainView: View {
    private enum Editing: Identifiable {
        case new, old(Purchase), budgets
        var id: String {
            switch self {
            case .new: "new"
            case .old(let purchase): purchase.id.uuidString
            case .budgets: "budgets"
            }
        }
    }

    @Environment(\.scenePhase) private var scenePhase
    @State private var shelf = Shelf()
    @State private var budgets = LiveRun(changeBudgets, in: world)
    @State private var speaker = Speaker()
    @State private var editing: Editing?
    /// Counted from today, so that the screen is right again after the month ends. Below zero for months to come.
    @State private var monthsAgo = 0

    private var month: Month { Month(of: Date()).moved(by: -monthsAgo) }
    /// One question at a time.
    private var isChanging: Bool {
        switch budgets.phase {
        case .working, .asking, .paused: true
        default: false
        }
    }

    private var showsChange: Bool { if case .idle = budgets.phase { false } else { true } }

    var body: some View {
        NavigationStack {
            List {
                if let problem = shelf.problem { Label(problem, systemImage: "exclamationmark.triangle") }
                if showsChange {
                    Section("Budget change") {
                        RunStatus(budgets) { count in Text(count == 0 ? "Nothing to change" : count == 1 ? "1 budget changed" : "\(count) budgets changed") }
                            // In a list, a tap beside plain buttons would press them.
                            .buttonStyle(.borderless)
                    }
                }
                if let now = shelf.now {
                    monthSection
                    ReviewSection(monthsAgo: monthsAgo, speaker: speaker).id("\(month.id) \(now.revision)")
                    categories(now.review(of: month))
                    purchases(now)
                    help
                }
            }
            .navigationTitle("Budget")
            .toolbar {
                ToolbarItem(placement: .primaryAction) { Button("Add purchase", systemImage: "plus") { editing = .new } }
                ToolbarItem(placement: .secondaryAction) { Button("Budgets and categories", systemImage: "slider.horizontal.3") { editing = .budgets }.disabled(isChanging) }
            }
            .disabled(shelf.now == nil && shelf.problem == nil)
        }
        .sheet(item: $editing) { what in
            switch what {
            case .new: PurchaseEditor(shelf: shelf, old: nil)
            case .old(let purchase): PurchaseEditor(shelf: shelf, old: purchase)
            case .budgets: BudgetEditor(shelf: shelf, month: month) { budgets.start($0) }
            }
        }
        .task {
            await shelf.load()
            // A question that was open when the app last closed.
            budgets.carryOn()
            // Saved reviews hold amounts. They aren't needed for longer.
            try? await world.clearRuns(endedBefore: Date(timeIntervalSinceNow: -86400))
        }
        .onChange(of: budgets.isBusy) { _, isBusy in
            if !isBusy { Task { await shelf.load() } }
        }
        .onChange(of: monthsAgo) { speaker.stop() }
        .onChange(of: scenePhase) { _, phase in
            // Nothing is read out from a locked phone.
            if phase == .active { Task { await shelf.load() } } else { speaker.stop() }
        }
    }

    private var monthSection: some View {
        Section {
            HStack {
                Button("Month before", systemImage: "chevron.left") { monthsAgo += 1 }
                Spacer()
                Text(month.name).font(.headline)
                Spacer()
                Button("Month after", systemImage: "chevron.right") { monthsAgo -= 1 }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
        }
    }

    private func categories(_ review: Review) -> some View {
        Section("Categories") {
            if review.lines.isEmpty { Text("No purchases and no budgets in this month yet").foregroundStyle(.secondary) }
            ForEach(review.lines, id: \.category) { line in ReviewRow(review: review, line: line) }
            Button("Budgets and categories") { editing = .budgets }.disabled(isChanging)
        }
    }

    private func purchases(_ now: Book) -> some View {
        Section("Purchases") {
            ForEach(now.purchases(in: month)) { purchase in
                Button { editing = .old(purchase) } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(purchase.what)
                            Text([purchase.day, purchase.category ?? "No category"].joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(purchase.isRefund ? "\(now.currency.text(-purchase.coins)) back" : now.currency.text(purchase.coins))
                    }
                }
                .foregroundStyle(.primary)
                .swipeActions {
                    Button("Delete", role: .destructive) {
                        let id = purchase.id
                        Task { shelf.problem = await shelf.change { $0.removePurchase(id) } }
                    }
                }
            }
            Button("Add purchase") { editing = .new }
        }
    }

    private var help: some View {
        Section("By voice and with the Action button") {
            Text("Say “Siri, start my Budget review”. For the Action button, choose Settings > Action Button > Shortcut > Budget review.")
                .font(.callout).foregroundStyle(.secondary)
            #if os(iOS)
            ShortcutsLink()
            #endif
        }
    }
}

/// The same review as Siri's. A new month or a changed book makes a new one of these, so an old review never stays.
private struct ReviewSection: View {
    let monthsAgo: Int
    let speaker: Speaker
    @State private var review = LiveRun(budgetReview, in: world)
    @State private var problem: String?

    var body: some View {
        Section("Review") {
            Button("Start review", systemImage: "chart.pie") {
                Task {
                    do {
                        review.start(try await reviewRequest(monthsAgo: monthsAgo, from: book))
                        problem = nil
                    } catch { problem = explained(error) }
                }
            }
            .disabled(review.isBusy)
            if let problem { Label(problem, systemImage: "exclamationmark.triangle") }
            RunStatus(review) { result in
                VStack(alignment: .leading, spacing: 8) {
                    Text(result.spoken)
                    Button(speaker.isSpeaking ? "Stop" : "Read aloud", systemImage: speaker.isSpeaking ? "stop.fill" : "speaker.wave.2") {
                        if speaker.isSpeaking { speaker.stop() } else { speaker.say(result.spoken) }
                    }
                }
            }
            .buttonStyle(.borderless)
        }
    }
}
