// Based on what `swift run agents intents` writes, but it takes a sound file.
// `swift run agents check` says so when the agent takes or gives something else than its intent here.
import AppIntents
import Foundation
import MemosKit
import Swarm
import SwarmApple
import UniformTypeIdentifiers

// agent: memo_tasks b73d996a6ee3f8e6670cdf50316ddd64
struct MemoTasksIntent: LongRunningIntent, CancellableIntent {
    static let title: LocalizedStringResource = "Tasks from a voice memo"
    static let description = IntentDescription("Puts the tasks in a voice memo into Reminders.")
    /// On a locked iPhone the person unlocks it first.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Memo", description: "The sound file.", supportedContentTypes: [.audio]) var sound: IntentFile
    @Parameter(title: "Recorded", description: "When it was recorded, if the file doesn't say so.") var recordedAt: Date?

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let end = sound.type?.preferredFilenameExtension ?? (sound.filename as NSString).pathExtension
        let file = folder.appendingPathComponent("memo.\(end.isEmpty ? "m4a" : end)")
        try sound.data.write(to: file)
        let (memo, isDateSure) = try await keep(file, recordedAt: recordedAt)
        // The copy above is new, so its own date says nothing.
        guard isDateSure else { throw IntentProblem("This file doesn't say when it was recorded. Fill in Recorded.") }
        let outcome = try await runAgent(memoTasks, memo, in: world)
        return .result(value: outcome.kind == .added ? outcome.count : 0, dialog: "\(outcome.message)")
    }
}

/// Shows it in Shortcuts, in Spotlight and on the Action button, and lets Siri start it by these phrases.
struct AgentShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: MemoTasksIntent(),
            phrases: ["Find the tasks in a memo with \(.applicationName)", "Tasks from a memo in \(.applicationName)"],
            shortTitle: "Tasks from a memo", systemImageName: "waveform"
        )
    }
}
