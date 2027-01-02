import Foundation
import Swarm

/// One voice memo on this phone.
@Generable public struct Memo {
    /// Stands for the sound itself. The same recording has the same code, however often it is imported.
    public var code: String
    /// The name of its sound file in the app's folder.
    public var file: String
    /// When it was recorded. "Tomorrow" counts from here.
    public var recordedAt: Date
    /// Where it was recorded, such as Africa/Nairobi.
    public var timeZone: String
}

/// One task as the model finds it: words from the memo, and no dates worked out.
@Generable public struct SpokenTask {
    /// What to do, in a few words that start with a verb, in the language of the memo.
    public var title: String
    /// The part of the memo that says so, copied word for word.
    public var said: String
    /// The words that say on which day or at what time, copied word for word, such as "tomorrow at nine". Empty if the memo gives none.
    public var when: String?
}

/// One task as the person sees it. The fields are shown in alphabetical order.
@Generable public struct Todo {
    public var task: String
    /// Such as "Sun 3 Jan 2027, 09:00". `Due` reads and writes it.
    public var when: String?
}

/// Everything one memo adds. It is one change, so that a memo is added as a whole or not at all.
@Generable public struct TodoList {
    public var tasks: [Todo]
    /// When the memo was recorded, for the person.
    public var memo: String
    /// The code of the memo.
    public var code: String
}

@Generable public struct Outcome {
    @Generable public enum Kind: String { case added, alreadyAdded, noWords, noTasks }
    public var kind: Kind
    public var count: Int
}

extension Outcome {
    /// For the screen and for Shortcuts.
    public var message: String {
        let tasks = count == 1 ? "1 task" : "\(count) tasks"
        return switch kind {
        case .added: "Added \(tasks) to Reminders."
        case .alreadyAdded: "The tasks of this memo were added before. Nothing was added again."
        case .noWords: "There are no words in this memo."
        case .noTasks: "There are no tasks in this memo."
        }
    }
}

public let tasksAdded = Tool<String, Int?>("tasks_added", "How many tasks a memo has already added to Reminders.", does: .reads, sends: .nowhere, resultMayReach: .nowhere)
public let writeDown = Tool<Memo, String>("write_down", "Writes down the words of a memo, on this phone.", does: .reads, sends: .nowhere, resultMayReach: .nowhere)
/// Gives how many it added. That is 0 when the memo's tasks are there already.
public let addTasks = Tool<TodoList, Int>("add_tasks", "Adds to Reminders.", does: .changes, sends: .nowhere, resultMayReach: .nowhere)

/// Puts the tasks in a voice memo into Reminders, after a yes.
public let memoTasks = #Agent("memo_tasks", "Puts the tasks in a voice memo into Reminders.") { (memo: Memo) in
    if let before = try await tasksAdded(memo.code) {
        return Outcome(kind: .alreadyAdded, count: before)
    }
    let words = try await writeDown(memo)
    if hasNoWords(words) {
        return Outcome(kind: .noWords, count: 0)
    }
    let spoken = try await ask(
        "This is what someone said in a voice memo to themselves. List each task they say they or someone else still has to do. Leave out what is already done, and what is only told or thought about. Give an empty list if there is no task.",
        about: words, as: [SpokenTask].self, long: .inPieces)
    let tasks = todos(spoken, words, memo)
    if tasks.isEmpty {
        return Outcome(kind: .noTasks, count: 0)
    }
    let added = try await addTasks(TodoList(tasks: tasks, memo: recordedText(memo), code: memo.code))
    if added == 0 {
        return Outcome(kind: .alreadyAdded, count: 0)
    }
    return Outcome(kind: .added, count: added)
}
