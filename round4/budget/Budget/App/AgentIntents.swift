// `swift run agents check` says so when an agent takes or gives something else than its intent here.
// Only the review can be started from outside the app. Budgets and suggestions need the screen.
import AppIntents
import BudgetKit
import Foundation
import Swarm
import SwarmApple

// agent: budget_review 32763c547060ad04925e3e0a6c703dee
struct BudgetReviewIntent: LongRunningIntent, CancellableIntent {
    static let title: LocalizedStringResource = "Budget review"
    static let description = IntentDescription("Says what you spent this month, what is left for each category and where you are over.")
    /// On a locked iPhone the person unlocks it first. An unlocked Apple Watch nearby isn't enough.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let revision: Int
        do { revision = try await books.read().revision } catch let failure as Failure { throw IntentProblem(failure.problem) }
        let review = try await runAgent(budgetReview, ReviewRequest(month: Day.month(Date()), revision: revision), in: world)
        await clearOldRuns()
        return .result(value: review.spoken, dialog: "\(review.spoken)")
    }
}

/// Shows the review in Shortcuts, in Spotlight and on the Action button, and lets Siri start it by these phrases.
struct AgentShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: BudgetReviewIntent(),
            phrases: [
                "Start my budget review in \(.applicationName)",
                "Start my \(.applicationName) review",
                "Budget review with \(.applicationName)",
            ],
            shortTitle: "Budget review", systemImageName: "chart.pie"
        )
    }
}
