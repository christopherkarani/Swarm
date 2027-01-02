import Foundation
import MemosKit
import Observation
import Swarm
import SwarmApple

/// What the screen shows: every memo, and the run that works on it.
@Observable @MainActor final class MemoScreen {
    private(set) var memos: [SavedMemo] = []
    var problem: String?
    @ObservationIgnored private var lives: [String: LiveRun<Memo, MemoResult>] = [:]

    func live(_ memo: SavedMemo) -> LiveRun<Memo, MemoResult> {
        if let live = lives[memo.id] { return live }
        let live = LiveRun(memoTasks, in: world)
        lives[memo.id] = live
        return live
    }

    /// Follows the library, and goes on with what was open when the app last closed.
    func watch() async {
        for memo in await library.all where memo.end == nil { live(memo).start(memo.memo) }
        for await now in await library.changes() { memos = now }
    }

    func add(_ sound: URL, name: String? = nil, deleting: Bool = false) async {
        do {
            let memo = try await bringIn(sound, name: name)
            if deleting { try? FileManager.default.removeItem(at: sound) }
            if memo.end == nil { live(memo).start(memo.memo) } else { problem = "“\(memo.name)” is already here. Nothing was added again." }
        } catch let failure as Failure {
            problem = failure.problem
        } catch {
            problem = error.localizedDescription
        }
    }

    func lookAgain(_ memo: SavedMemo) async {
        try? await library.reopen(memo.id)
        live(memo).start(memo.memo)
    }

    /// Its sound, its words and everything Swarm saved about it. The tasks stay in Reminders.
    func remove(_ memo: SavedMemo) async {
        live(memo).stop()
        lives[memo.id] = nil
        for run in (try? await library.remove(memo.id)) ?? [] { try? await runs.remove(run) }
    }
}
