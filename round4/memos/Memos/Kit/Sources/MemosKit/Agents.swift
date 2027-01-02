import Foundation
import Swarm

/// One recording. The same sound always has the same id.
@Generable public struct Memo {
    public var id: String
    public var recordedAt: Date
    /// The time zone it was recorded in, such as Europe/Paris.
    public var zone: String
}

/// What the model finds. It only copies what was said. Code works out the day, because small models can't count days.
@Generable public struct SaidTask {
    /// The sentence of the memo that this comes from, copied word for word.
    public var sentence: String
    public var kind: SaidKind
    /// What has to be done, in a few words that start with a verb. Names stay as they were said. No day or time.
    public var title: String
    /// The words for the day and the time, copied exactly as they were said. Left out when none were said.
    public var when: String?
}

/// Is it still to be done?
@Generable public enum SaidKind: String {
    /// Someone still has to do this.
    case toDo
    /// This has already happened or was already done.
    case alreadyDone
    /// A story, a feeling, an opinion or a remark.
    case justTalk
}

/// A task as the person sees it before the yes, and as it goes to Reminders.
@Generable public struct NewTask {
    public var title: String
    /// Such as "Friday 8 January 2027 at 15:00", or without a time.
    public var due: String?
    /// The words for the day and time, as they were said.
    public var said: String?
    /// Which memo it is from. It ends with a mark that no other task has.
    public var from: String
}

@Generable public struct FoundTasks {
    public var memo: Memo
    public var tasks: [NewTask]
}

public let writeDown = Tool<Memo, String>(
    "write_down", "Writes down what is said in a memo.", does: .reads, sends: .nowhere, resultMayReach: .nowhere)
public let knownTasks = Tool<Memo, [NewTask]?>(
    "known_tasks", "The tasks that were found in this memo before.", does: .reads, sends: .nowhere, resultMayReach: .nowhere)
/// The first list for a memo stays, and is what everyone gets. So reading a memo again can't give the same task in other words.
public let keepTasks = Tool<FoundTasks, [NewTask]>(
    "keep_tasks", "Keeps the list of tasks found in a memo, in this app.", does: .changes, sends: .nowhere, resultMayReach: .nowhere, afterCrash: .sendAgain)
public let wasAdded = Tool<NewTask, Bool>(
    "was_added", "Whether this task was already put in Reminders.", does: .reads, sends: .nowhere, resultMayReach: .nowhere)
public let addTask = Tool<NewTask, Nothing>("add_task", "Adds a task to Reminders.", does: .changes, sends: .nowhere)

/// The tasks in a memo's words: the same list every time.
public let findTasks = #Agent("find_tasks", "Finds the tasks in the words of a voice memo.") { (memo: Memo) in
    if let known = try await knownTasks(memo) { return known }
    let words = try await writeDown(memo)
    let said = try await ask(
        """
        These are the words of a voice memo. List everything the speaker says that they or someone else still has to do. \
        Go through it sentence by sentence and leave no task out. Two things to do are two tasks. \
        Never add a task, a day or a time that wasn't said. If there is nothing to do in it, give an empty list.
        """,
        about: words, as: [SaidTask].self, long: .inPieces)
    let tasks = tidyTasks(said, words, memo)
    guard !tasks.isEmpty else { return [] }
    return try await keepTasks(FoundTasks(memo: memo, tasks: tasks))
}

/// Puts the tasks of a voice memo in Reminders, after one yes.
public let memoToTasks = #Agent("memo_to_tasks", "Puts the tasks in a voice memo in Reminders.") { (memo: Memo) in
    let words = try await writeDown(memo)
    guard hasWords(words) else { return "No words were heard in this memo, so nothing was added." }
    let tasks = try await findTasks(memo)
    guard !tasks.isEmpty else { return "There are no tasks in this memo, so nothing was added." }
    let new = try await collect(tasks, as: NewTask.self) { task in
        if try await wasAdded(task) { return nil }
        return task
    }
    guard !new.isEmpty else { return "The tasks in this memo were already added." }
    for task in new {
        try await addTask(task)
    }
    return addedText(new.count)
}
