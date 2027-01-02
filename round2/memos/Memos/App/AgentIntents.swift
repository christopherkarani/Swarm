// Written by hand from `swift run agents intents`: a Shortcut gives a file, and the agent takes a memo from the library.
// `swift run agents check` says so when the agent takes or gives something else than its intent here.
import AppIntents
import Foundation
import MemosKit
import Swarm
import SwarmApple

// agent: memo_tasks fad9feace91c8997af2755818a56ebf7
struct MemoTasksIntent: LongRunningIntent, CancellableIntent {
    static let title: LocalizedStringResource = "Turn a voice memo into tasks"
    static let description = IntentDescription("Writes down a recording and adds its tasks to Reminders, all on this device.")
    /// On a locked iPhone the person unlocks it first.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Recording", description: "A voice memo or another sound file.", supportedContentTypes: [.audio]) var recording: IntentFile

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let name = URL(fileURLWithPath: recording.filename)
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(name.pathExtension.isEmpty ? "m4a" : name.pathExtension)")
        try recording.data.write(to: copy)
        defer { try? FileManager.default.removeItem(at: copy) }
        let memo = try await bringIn(copy, name: name.deletingPathExtension().lastPathComponent)

        let result = try await runAgent(memoTasks, memo.memo, in: world)
        let count = result.tasks.count
        let dialog: IntentDialog = switch result.outcome {
        case .added: "Added \(count) tasks to Reminders"
        case .already: "The tasks of this memo are in Reminders already"
        case .noTasks: "There are no tasks in this memo"
        case .silent: "Nothing was said in this memo"
        }
        return .result(value: result.outcome == .added ? count : 0, dialog: dialog)
    }
}

/// For the Action button: opens the app and records.
struct RecordMemoIntent: AppIntent {
    static let title: LocalizedStringResource = "Record a memo"
    static let description = IntentDescription("Opens the app and starts recording.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        await Recorder.shared.start()
        return .result()
    }
}

/// Shows these in Shortcuts, in Spotlight and on the Action button, and lets Siri start them by these phrases.
struct AgentShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RecordMemoIntent(),
            phrases: ["Record with \(.applicationName)", "New memo in \(.applicationName)"],
            shortTitle: "Record a memo", systemImageName: "mic"
        )
        AppShortcut(
            intent: MemoTasksIntent(),
            phrases: ["Find tasks with \(.applicationName)", "Turn a recording into tasks with \(.applicationName)"],
            shortTitle: "Memo to tasks", systemImageName: "checklist"
        )
    }
}
