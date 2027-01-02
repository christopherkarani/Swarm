// Started from `swift run agents intents`, which can't write the one for `change_budget`, as it takes a list.
// `swift run agents check` says so when an agent takes or gives something else than its intent here.
//
// All of them show what is private, so the iPhone itself has to be unlocked first. `.requiresAuthentication` would be
// content with an unlocked Apple Watch. They have no `ReturnsValue`, so no other Shortcut can pass the sums on.
import AppIntents
import BudgetKit
import Swarm
import SwarmApple
import SwiftUI

// agent: budget_review b2b56957647c0b1771895cf3e0bfbd5e
struct BudgetReviewIntent: LongRunningIntent, CancellableIntent {
    static let title: LocalizedStringResource = "Budget review"
    static let description = IntentDescription("Says where this month's money went, against your budget.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        do {
            let result = try await runAgent(budgetReview, in: world)
            return .result(dialog: "\(result.spoken)", view: ReviewLines(review: result).padding())
        } catch let problem as IntentProblem {
            throw IntentProblem(readable(problem))
        }
    }
}

// agent: log_spending 7f19e3241d854781e8fad3f17c6a8906
struct LogSpendingIntent: LongRunningIntent, CancellableIntent {
    static let title: LocalizedStringResource = "Log spending"
    static let description = IntentDescription("Writes down something you bought.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Amount", description: "What it cost, such as 4.50.", requestValueDialog: "How much was it?") var amount: Double
    @Parameter(title: "What", description: "What it was for, or where, such as Coffee.", requestValueDialog: "What was it for?") var what: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        do {
            let result = try await runAgent(logSpending, Purchase(amount: amount, what: what), in: world)
            return .result(dialog: "\(result)")
        } catch let problem as IntentProblem {
            throw IntentProblem(readable(problem))
        }
    }
}

// agent: change_budget c4005e5113e20a492dc95cdacf04086d
struct ChangeBudgetIntent: LongRunningIntent, CancellableIntent {
    static let title: LocalizedStringResource = "Change a budget"
    static let description = IntentDescription("Changes what may be spent on something in a month. It asks before it does.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Category", description: "Such as Groceries.", requestValueDialog: "Which category?") var category: String
    @Parameter(title: "Amount", description: "For one month. 0 takes the budget away.", requestValueDialog: "How much a month?") var amount: Double

    func perform() async throws -> some IntentResult & ProvidesDialog {
        do {
            let result = try await runAgent(changeBudget, [Wish(category: category, amount: amount)], in: world)
            return .result(dialog: "\(result)")
        } catch let problem as IntentProblem {
            // Also after a no, which is an answer and not an error.
            return .result(dialog: "\(readable(problem))")
        }
    }
}

private func readable(_ problem: IntentProblem) -> String { plain(String(localized: problem.localizedStringResource)) }

/// Shows these in Shortcuts, in Spotlight and on the Action button, and lets Siri start them by these phrases. Each phrase
/// needs the app's name, which is Budget: "Start my Budget review".
struct AgentShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: BudgetReviewIntent(),
            phrases: [
                "Start my \(.applicationName) review", "Start \(.applicationName) review", "My \(.applicationName) review",
                "Review my \(.applicationName)", "How is my \(.applicationName)",
            ],
            shortTitle: "Budget review", systemImageName: "chart.pie"
        )
        AppShortcut(
            intent: LogSpendingIntent(),
            phrases: ["Log spending in \(.applicationName)", "Add spending to \(.applicationName)", "I spent money in \(.applicationName)"],
            shortTitle: "Log spending", systemImageName: "plus.circle"
        )
        AppShortcut(
            intent: ChangeBudgetIntent(),
            phrases: ["Change my \(.applicationName)", "Set a budget in \(.applicationName)"],
            shortTitle: "Change a budget", systemImageName: "slider.horizontal.3"
        )
    }
}
