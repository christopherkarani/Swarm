// Written by `swift run agents intents`. It is ordinary code: change titles, phrases and answers as you like.
// `swift run agents check` says so when an agent takes or gives something else than its intent here.
import AppIntents
import LettersKit
import Swarm
import SwarmApple

// agent: school_letter 4d4e6b2aaf7564d6779e5e777ea536f1
struct SchoolLetterIntent: LongRunningIntent, CancellableIntent {
    static let title: LocalizedStringResource = "School letter"
    static let description = IntentDescription("Puts a school letter's dates on the calendar.")
    /// On a locked iPhone the person unlocks it first. An agent without private data can have `.alwaysAllowed`.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Letter", description: "The words of the letter.") var letter: String?
    @Parameter(title: "Photo", description: "A photo of the letter, when its words aren't there.", supportedContentTypes: [.image]) var photo: IntentFile?

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        var text = letter ?? ""
        if let photo {
            let words = await LetterPhoto.words(in: photo.data)
            text = text.isEmpty ? words : text + "\n" + words
        }
        // Without any words the agent says that it can't read the letter, and adds nothing.
        let result = try await runAgent(schoolLetter, text, in: world)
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
