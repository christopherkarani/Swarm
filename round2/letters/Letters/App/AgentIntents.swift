// Written by `swift run agents intents`, and then given the photos. It is ordinary code: change titles, phrases and answers as you like.
// `swift run agents check` says so when an agent takes or gives something else than its intent here.
import AppIntents
import LettersKit
import Swarm
import SwarmApple

// agent: school_letter 4d4e6b2aaf7564d6779e5e777ea536f1
struct SchoolLetterIntent: LongRunningIntent, CancellableIntent {
    static let title: LocalizedStringResource = "Add a school letter's dates"
    static let description = IntentDescription("Finds the dates in a school letter and puts them on the calendar.")
    /// On a locked iPhone the person unlocks it first.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Text", description: "The words of the letter.") var text: String?
    @Parameter(title: "Pages", description: "Photos or a PDF of the letter.", supportedContentTypes: [.image, .pdf]) var pages: [IntentFile]?

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        if text == nil, pages?.isEmpty != false { throw $text.needsValueError("What does the letter say?") }
        let read = await words(in: (pages ?? []).map(\.data))
        let letter = [text ?? "", read].filter { !$0.isEmpty }.joined(separator: "\n\n")
        let result = try await runAgent(schoolLetter, letter, in: world)
        return .result(value: result, dialog: "\(result)")
    }
}

/// Shows the agents in Shortcuts, in Spotlight and on the Action button, and lets Siri start them by these phrases.
struct AgentShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SchoolLetterIntent(),
            phrases: ["Read a school letter with \(.applicationName)", "School letter in \(.applicationName)"],
            shortTitle: "School letter", systemImageName: "envelope.open"
        )
    }
}
