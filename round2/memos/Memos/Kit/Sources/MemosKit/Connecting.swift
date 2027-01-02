import Foundation
import Swarm

/// Where tasks go. On the phone it is Reminders.
public protocol TaskList: Sendable {
    /// The tasks that carry this memo's mark, also finished ones. Nil if there are none.
    func tasks(of memo: String) async throws -> [NewTask]?
    /// Adds all of them or none, each with the memo's mark.
    func add(_ tasks: [NewTask], of memo: String) async throws
}

extension World {
    /// Connects the agent's tools, and keeps the library up to date with what comes of each run.
    ///
    /// - Parameter writing: Turns a sound file into words, on this device.
    public func connecting(_ library: MemoLibrary, to list: any TaskList, writing: @escaping @Sendable (URL) async throws -> String) -> World {
        let turn = OneAtATime()
        return providing(writeDown) { memo, context in
            try await library.used(context.run, for: memo.id)
            // Listening to an hour takes a while, so each memo is written down once.
            if let words = await library.memo(memo.id)?.words { return words }
            let sound = try await library.sound(of: memo.id)
            let words = try await turn.run { try await writing(sound) }
            try await library.wrote(words, of: memo.id)
            return words
        }
        .providing(findTasks) { written in
            if let tasks = await library.tasks(madeFrom: written) { return tasks }
            return try await list.tasks(of: written.memo.id)
        }
        .providing(addTasks, happened: { new in
            // After the app was closed in the middle, this looks before anything is added again.
            try await list.tasks(of: new.memo) == nil ? nil : Nothing()
        }) { new in
            try await list.add(new.tasks, of: new.memo)
            // Right away, so that a second run of the same memo finds them. They are in the list now, so this must not
            // fail: the marks in the list are enough.
            try? await library.finish(new.memo, .added, new.tasks)
            return Nothing()
        }
        .telling { news in
            guard news.run.agent.name == memoTasks.blueprint.name, let memo = try? news.run.input.decoded(as: Memo.self) else { return }
            switch news.kind {
            case .question: break
            case .done(let value):
                let result = try value.decoded(as: MemoResult.self)
                let end: SavedMemo.End = switch result.outcome {
                case .added: .added
                case .already: .already
                case .noTasks: .noTasks
                case .silent: .silent
                }
                try await library.finish(memo.id, end, result.tasks)
            case .failed:
                let saidNo = news.run.events.contains { if case .answered(.no, _, _) = $0.fact { true } else { false } }
                if saidNo { try await library.finish(memo.id, .declined) }
            }
        }
    }
}

/// Runs one thing after another. Two recordings at once are too much for an older phone.
private actor OneAtATime {
    private var isBusy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func run<T: Sendable>(_ body: @Sendable () async throws -> T) async throws -> T {
        if isBusy { await withCheckedContinuation { waiting.append($0) } }
        isBusy = true
        defer { if waiting.isEmpty { isBusy = false } else { waiting.removeFirst().resume() } }
        try Task.checkCancellation()
        return try await body()
    }
}
