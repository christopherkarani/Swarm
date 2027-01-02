// Written by `swift run agents intents`. It is ordinary code: change titles, phrases and answers as you like.
// `swift run agents check` says so when an agent takes or gives something else than its intent here.
import AppIntents
import CookKit
import Swarm
import SwarmApple

// agent: cook_along 54275ff57e631d589832a4dba79c5342
struct CookAlongIntent: LongRunningIntent, CancellableIntent {
    static let title: LocalizedStringResource = "Cook along"
    static let description = IntentDescription("Reads your recipes aloud while you cook, step by step, and keeps timers.")
    /// Recipes aren't private, and nobody unlocks a phone with dough on their hands.
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(title: "Message", description: "What the person says") var text: String

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let result = try await runAgent(cookAlong, Message(text), in: world)
        return .result(value: result, dialog: "\(words(for: result))")
    }
}

/// "Hey Siri, next step in Cook" works without opening the app.
struct NextStepIntent: LongRunningIntent, CancellableIntent {
    static let title: LocalizedStringResource = "Next step"
    static let description = IntentDescription("Goes on to the next step of the open recipe and reads it.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let result = try await runAgent(cookAlong, Message("next"), in: world)
        return .result(value: result, dialog: "\(words(for: result))")
    }
}

/// Shows the agents in Shortcuts, in Spotlight and on the Action button, and lets Siri start them by these phrases.
struct AgentShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CookAlongIntent(),
            phrases: ["Cook along with \(.applicationName)", "Cook along in \(.applicationName)"],
            shortTitle: "Cook along", systemImageName: "fork.knife"
        )
        AppShortcut(intent: NextStepIntent(), phrases: ["Next step in \(.applicationName)", "Next step with \(.applicationName)"], shortTitle: "Next step", systemImageName: "forward.end")
    }
}
