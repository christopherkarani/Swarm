import Foundation
import Swarm

/// What the app needs from Apple's Reminders. Tests have one of their own.
public protocol RemindersList: Sendable {
    /// How many reminders this memo has there, done ones too.
    func count(ofMemo code: String) async throws -> Int
    /// Adds all of them, marked with the memo's code, or throws and adds none.
    func add(_ list: TodoList) async throws
}

/// Adds the tasks of each memo once, whatever the model calls them the next time and however often the app is closed in between.
///
/// Reminders itself is asked, which settles a crash. A file remembers the memo too, for reminders that the person has deleted since.
public actor OnceOnly {
    private let list: any RemindersList
    private let file: URL
    private var busy: Set<String> = []

    public init(_ list: any RemindersList, remembering file: URL) {
        self.list = list
        self.file = file
    }

    /// How many tasks this memo added, or nil if it never did.
    public func added(_ code: String) async throws -> Int? {
        if let count = try remembered()[code] { return count }
        let count = try await list.count(ofMemo: code)
        guard count > 0 else { return nil }
        // If this can't be saved, Reminders still knows.
        try? remember(code, count)
        return count
    }

    /// Adds them, and gives how many. Gives 0 if this memo was there already.
    public func add(_ tasks: TodoList) async throws -> Int {
        // The screen and a Shortcut can come at the same time.
        while busy.contains(tasks.code) { try await Task.sleep(for: .milliseconds(50)) }
        busy.insert(tasks.code)
        defer { busy.remove(tasks.code) }
        if try await added(tasks.code) != nil { return 0 }
        do {
            try await list.add(tasks)
        } catch let problem {
            // Only what was certainly not made may fail. Otherwise Swarm looks it up.
            guard !(problem is OutcomeUnknown), let count = try? await list.count(ofMemo: tasks.code) else { throw OutcomeUnknown() }
            if count == 0 { throw problem }
        }
        try? remember(tasks.code, tasks.tasks.count)
        return tasks.tasks.count
    }

    /// The codes of all memos that are done.
    public func all() throws -> Set<String> { Set(try remembered().keys) }

    private func remembered() throws -> [String: Int] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        return try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: file))
    }

    private func remember(_ code: String, _ count: Int) throws {
        var all = try remembered()
        all[code] = count
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(all).write(to: file, options: .atomic)
    }
}

/// The World of the app, and of the tests, which bring a model, words and a Reminders of their own.
public func memoWorld(_ name: String, model: any Model, store: any RunStore, reminders: OnceOnly, words: @escaping @Sendable (Memo) async throws -> String) -> World {
    // Nothing of a memo may go anywhere, whatever model is given here.
    World(name, models: [.standard: model], mayReach: .nowhere, store: store)
        .providing(tasksAdded) { code in try await reminders.added(code) }
        .providing(writeDown, words)
        .providing(addTasks, happened: { list in try await reminders.added(list.code) }) { list in try await reminders.add(list) }
}
