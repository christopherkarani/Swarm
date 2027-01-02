import Swarm

/// What rings when the app is closed. On the phone that is a notification.
public protocol Alarms: Sendable {
    /// Returns whether it will ring.
    func set(_ timer: KitchenTimer) async -> Bool
    func cancel(_ timer: KitchenTimer) async
}

/// The code behind each tool. The app, the commands and the tests share it.
///
/// Conversations are kept in memory alone. What has to last, the recipes, the place and the timers, is in the kitchen's file.
public func cookingWorld(_ name: String, _ kitchen: Kitchen, model: any Model, alarms: any Alarms, store: any RunStore = MemoryStore()) -> World {
    // Only `.small`: with a `.standard` of 4,096 tokens, Swarm would soon begin to sum up old commands, which nothing reads.
    World(name, models: [.small: model.failingAtOnce()], mayReach: .nowhere, store: store)
        .providing(readRecipe) { try await kitchen.current().recipe }
        .providing(move) { try await kitchen.move($0) }
        .providing(setTimer) { wish in
            let timer = try await kitchen.setTimer(seconds: wish.number, label: wish.label)
            return TimerSet(seconds: timer.seconds, label: timer.label, ringsWhenClosed: await alarms.set(timer))
        }
        .providing(readTimers) { try await kitchen.timersLeft() }
        .providing(cancelTimer) { wish in
            let cancelled = try await kitchen.cancelTimers(wish)
            for timer in cancelled { await alarms.cancel(timer) }
            return cancelled.map(\.name)
        }
        // The person asked for these in so many words, and each can be undone.
        .allowing(move, setTimer, cancelTimer)
}
