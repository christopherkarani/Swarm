import Swarm

/// One recording in the app's library.
@Generable public struct Memo {
    /// Stands for the exact sound: the same recording always has the same id.
    public var id: String
    /// The day it was recorded, such as 2027-01-31.
    public var day: String
}

/// What was said in a memo.
@Generable public struct WrittenMemo {
    public var memo: Memo
    public var words: String
}

/// A task as the model hears it.
@Generable public struct SpokenTask {
    /// What to do, as a short instruction in the speaker's language, such as "Call the dentist".
    public var title: String
    /// The speaker's own words about when, such as "by Friday". Leave it out if nothing was said about when.
    public var when: String?
    /// The day those words mean, such as 2027-01-31. Leave it out if they name no day.
    public var day: String?
    /// The time of day, such as 15:30. Leave it out if no clock time was said.
    public var time: String?
}

/// A task as it goes to Reminders.
@Generable public struct NewTask {
    public var title: String
    /// Such as 2027-01-31.
    public var day: String?
    /// Such as 15:30. Only with a day.
    public var time: String?
    /// What was said about when, if no day came of it.
    public var note: String?
}

@Generable public struct TasksOfMemo {
    public var memo: String
    public var tasks: [NewTask]
}

@Generable public enum MemoOutcome: String {
    /// The tasks are in Reminders now.
    case added
    /// They were there before, from the same memo.
    case already
    /// Something was said, and there is nothing to do in it.
    case noTasks
    /// Nobody said anything.
    case silent
}

@Generable public struct MemoResult {
    public var outcome: MemoOutcome
    public var tasks: [NewTask]
}

// What is said in a memo may go nowhere. `check` then refuses a World whose model is in the cloud.
public let writeDown = Tool<Memo, String>("write_down", "Writes down what is said in a voice memo, on this device.", does: .reads, sends: .nowhere, resultMayReach: .nowhere)
public let findTasks = Tool<WrittenMemo, [NewTask]?>("find_tasks", "The tasks that were already made from this memo, if any.", does: .reads, sends: .nowhere, resultMayReach: .nowhere)
/// All tasks of a memo in one change: either all are there afterwards, or none.
public let addTasks = Tool<TasksOfMemo, Nothing>("add_tasks", "Adds the tasks of a voice memo to Reminders.", does: .changes, sends: .nowhere)

/// Turns a voice memo into tasks in Reminders, on the device and only once.
public let memoTasks = #Agent("memo_tasks", "Turns a voice memo into tasks in Reminders.") { (memo: Memo) in
    let words = try await writeDown(memo)
    if let before = try await findTasks(WrittenMemo(memo: memo, words: words)) {
        return MemoResult(outcome: .already, tasks: before)
    }
    let text = sentences(words)
    guard !text.isEmpty else { return MemoResult(outcome: .silent, tasks: []) }

    let days = nextDays(memo.day)
    let heard = try await ask(
        """
        This is what someone said in a voice memo to themselves. List every task in it: things they have to do, want to do, or \
        want to be reminded of. Keep names, amounts and places in the title. List a task once, also when it is said twice, and leave \
        out what they took back. Thoughts, stories, and things that are already done are not tasks. Many memos have no task: the list is then empty.
        The memo was recorded on the first of these days:
        \(days)
        """,
        about: text, as: [SpokenTask].self, long: .inPieces)
    let tasks = tidy(heard, memo.day)
    guard !tasks.isEmpty else { return MemoResult(outcome: .noTasks, tasks: []) }

    try await addTasks(TasksOfMemo(memo: memo.id, tasks: tasks))
    return MemoResult(outcome: .added, tasks: tasks)
}
