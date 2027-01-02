// Begun with `swift run agents intents`. `swift run agents check` says so when the agent takes or gives something else
// than the intent here. The other agents have no intent: budgets are changed in the app, where the person sees them all.
import AppIntents
import BudgetKit
import Swarm
import SwarmApple
import SwiftUI
#if os(iOS)
import UIKit
#endif

enum ReviewMonth: String, AppEnum {
    case current, last
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Month"
    static let caseDisplayRepresentations: [ReviewMonth: DisplayRepresentation] = [.current: "this month", .last: "last month"]
}

// agent: budget_review d9ca8c2e664244d5cb23828c7aabbe02
struct BudgetReviewIntent: LongRunningIntent, CancellableIntent {
    static let title: LocalizedStringResource = "Budget review"
    static let description = IntentDescription("Says what was spent in a month, what is left and what is over.")
    /// A locked iPhone has to be unlocked first.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static var parameterSummary: some ParameterSummary { Summary("Review my budget for \(\.$month)") }

    @Parameter(title: "Month", default: .current) var month: ReviewMonth

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        let request: ReviewRequest
        do { request = try await reviewRequest(monthsAgo: month == .last ? 1 : 0, from: book) } catch { throw IntentProblem(explained(error)) }
        let review = try await runAgent(budgetReview, request, in: world)
        #if os(iOS)
        // The phone may have been locked while this worked.
        guard UIApplication.shared.isProtectedDataAvailable else { throw IntentProblem("Unlock your iPhone to hear the review.") }
        #endif
        // All of it where there is only a voice, and one sentence where the card shows the rest.
        return .result(dialog: IntentDialog(full: "\(review.spoken)", supporting: "\(review.short)"), view: ReviewCard(review: review))
    }
}

/// Shows the review in Shortcuts, in Spotlight and on the Action button, and lets Siri start it by these phrases.
/// Apple wants the app's name in each. It is "Budget", so that "Start my Budget review" is one.
struct AgentShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: BudgetReviewIntent(),
            phrases: [
                "Start my \(.applicationName) review",
                "Review my \(.applicationName)",
                "Review my \(.applicationName) for \(\.$month)",
                "Start my budget review in \(.applicationName)",
                "Budget review in \(.applicationName)",
            ],
            shortTitle: "Budget review", systemImageName: "chart.pie"
        )
    }
}
