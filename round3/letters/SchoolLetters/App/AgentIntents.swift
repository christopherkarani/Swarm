// Written by `swift run agents intents`. It is ordinary code: change titles, phrases and answers as you like.
// `swift run agents check` says so when an agent takes or gives something else than its intent here.
import AppIntents
import SchoolLettersKit
import Swarm
import SwarmApple

// agent: school_letter 83d912d20fa4ea9edbca66eda53ff74a
struct SchoolLetterIntent: LongRunningIntent, CancellableIntent {
    static let title: LocalizedStringResource = "School letter"
    static let description = IntentDescription("Puts a school letter's dates on the calendar.")
    /// On a locked iPhone the person unlocks it first. An agent without private data can have `.alwaysAllowed`.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Text", description: "The words of the letter.") var text: String?
    @Parameter(title: "Photo", description: "A photo of the letter, when its words aren't there.", supportedContentTypes: [.image]) var photo: IntentFile?

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let result = try await runAgent(schoolLetter, Letter(text: text, photo: photo.map { Image($0) }), in: world)
        return .result(value: result, dialog: "\(result)")
    }
}

/// Shows the agents in Shortcuts, in Spotlight and on the Action button, and lets Siri start them by these phrases.
struct AgentShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SchoolLetterIntent(),
            phrases: ["School letter with \(.applicationName)", "School letter in \(.applicationName)"],
            shortTitle: "School letter", systemImageName: "envelope.open"
        )
    }
}
