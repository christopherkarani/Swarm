import Foundation
import Swarm

/// The Reminders app, or a stand-in for it.
public protocol ReminderList: Sendable {
    /// Whether a reminder with this mark is there, finished or not.
    func has(_ mark: String) async throws -> Bool
    /// Adds it with its mark. Throws only if it certainly wasn't added.
    func add(_ task: NewTask) async throws
}

/// Everything `memoToTasks` needs. The app and the tests use the same one, with other ears and another list.
///
/// `mayReach: .nowhere` refuses any model that isn't on this device.
public func memoWorld(
    model: any Model, library: Library, reminders: any ReminderList, store: any RunStore, ears: @escaping @Sendable (URL) async throws -> String
) -> World {
    // First what this app knows, so that a reminder the person deleted doesn't come back.
    let isThere: @Sendable (NewTask) async throws -> Bool = { task in
        if try await library.wasAdded(task) { return true }
        guard try await reminders.has(task.mark) else { return false }
        try await library.noteAdded(task)
        return true
    }
    return World("phone", models: [.small: model, .standard: model], mayReach: .nowhere, store: store)
        .providing(writeDown) { memo in try await library.words(memo.id, by: ears) }
        .providing(knownTasks) { memo in try await library.tasks(memo.id) }
        .providing(keepTasks) { found in try await library.keep(found) }
        .allowing(keepTasks)   // Only the app's own list. Reminders always waits for a yes.
        .providing(wasAdded, isThere)
        .providing(addTask, happened: { task in try await isThere(task) ? Nothing() : nil }) { task in
            // An older question about the same memo may have been answered meanwhile.
            if try await isThere(task) { return Nothing() }
            try await reminders.add(task)
            // It is in Reminders now, and can be found there, even if this can't be saved.
            try? await library.noteAdded(task)
            return Nothing()
        }
}
