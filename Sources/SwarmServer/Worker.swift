import Dispatch
import Foundation
import Logging
import Swarm

/// Answers chats and carries runs forward on a server: new ones, answered ones, paused ones, and ones whose server died.
///
/// Start one in every server process. They share the work through the store.
///
/// ```swift
/// try await Worker(world, agents: [schoolLetter]).run()     // returns after SIGTERM, with every run saved
/// ```
public struct Worker: Sendable {
    private let world: World
    private let agents: [String: any AnyAgent]
    private let signal: StopSignal
    private let atOnce: Int
    private let pause: Double
    private let grace: Double
    private let logger: Logger

    /// - Parameters:
    ///   - agents: Every agent whose runs this process carries on. Their ordinary functions come with them.
    ///   - runs: How many runs this process works on at the same time.
    ///   - checkingEvery: Seconds between looks for new work when there is none.
    ///   - grace: Seconds that work under way gets after a stop. Keep it below what your platform allows
    ///     before it kills the process, which is often 30.
    public init(_ world: World, agents: [any AnyAgent], runs atOnce: Int = 16, checkingEvery pause: Double = 1, grace: Double = 20, logger: Logger = Logger(label: "swarm.worker")) {
        signal = StopSignal()
        self.world = world.stopping(on: signal)
        self.agents = Dictionary(agents.map { ($0.blueprint.name, $0) }) { first, _ in first }
        self.atOnce = atOnce
        self.pause = pause
        self.grace = grace
        self.logger = logger
    }

    /// Stops taking on runs, and pauses the ones under way.
    public func stop(_ reason: String = "The server is stopping") { signal.stop(reason, within: grace) }

    /// Works until `stop()`, until the task is cancelled, or until the process gets one of these signals.
    public func run(stoppingOn signals: [Int32] = [SIGTERM, SIGINT]) async throws {
        let sources = signals.map { number in
            Foundation.signal(number, SIG_IGN) // Otherwise it ends the process before anything is saved.
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { stop("The server got signal \(number)") }
            source.resume()
            return source
        }
        defer { for source in sources { source.cancel() } }

        await withTaskCancellationHandler {
            await withTaskGroup(of: String.self) { group in
                var busy: Set<String> = []
                /// Runs that can't go on here, such as after a tool was removed. They are left alone for a minute.
                var troubled: [String: Date] = [:]
                var tidyAt = Date.distantPast
                while signal.reason == nil {
                    var added = false
                    do {
                        let now = Date()
                        troubled = troubled.filter { $0.value > now }
                        let free = atOnce - busy.count
                        if now > tidyAt {
                            tidyAt = now.addingTimeInterval(30)
                            try await tidy(before: now.addingTimeInterval(-60))
                        }
                        let found = free > 0 ? try await world.store.ready(limit: free + troubled.count) : []
                        if free > 0, try await beginTurns(free) { added = true }
                        for id in found.filter({ !busy.contains($0) && troubled[$0] == nil }).prefix(free) {
                            busy.insert(id)
                            added = true
                            group.addTask { await drive(id) ? id : "!" + id }
                        }
                    } catch {
                        logger.error("Can't look for runs: \(error)")
                    }
                    // Wait for a run to finish, or for the next look.
                    let wait = added ? 0.01 : pause
                    group.addTask { try? await Task.sleep(for: .seconds(wait)); return "" }
                    while let done = await group.next() {
                        if done.isEmpty { break }
                        let id = done.hasPrefix("!") ? String(done.dropFirst()) : done
                        busy.remove(id)
                        if done.hasPrefix("!") { troubled[id] = Date(timeIntervalSinceNow: 60) }
                    }
                }
                await group.waitForAll()
            }
        } onCancel: {
            stop("Cancelled")
        }
    }

    /// Clears away what was forgotten, once the answers that say so have been read.
    private func tidy(before: Date) async throws {
        guard let facts = world.store as? any FactStore else { return }
        for person in try await facts.forgetting(before: before, limit: 20) { try await world.tidy(person) }
    }

    /// Begins the next turn of chats with new messages. The turns are then ready as any other run is.
    private func beginTurns(_ limit: Int) async throws -> Bool {
        guard world.store is any ChatStore else { return false }
        var began = false
        for id in try await world.chats.readyChats(limit: limit * 4) {
            guard let name = try await world.chats.chat(id)?.agent, let agent = agents[name] else { continue }
            if try await world.advance(id, agent) != nil { began = true }
        }
        return began
    }

    /// Returns false if this run can't go on here now.
    private func drive(_ id: String) async -> Bool {
        do {
            let run = try await world.drive(id)
            logger.debug("Run \(id) is \(run.status.rawValue)")
            // The answer is out. Get the next one ready.
            if run.status == .done, let chat = run.chat, chat.number > 0, signal.reason == nil { await world.settle(chat.chat, tidying: false) }
            return true
        } catch StoreError.busy, StoreError.leaseLost {
            return true // Another server has it.
        } catch {
            logger.error("Run \(id) can't go on: \(error)")
            return false
        }
    }
}
