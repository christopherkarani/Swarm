import AudioToolbox
import AVFAudio
import Foundation
import Observation
import RecipesKit
import Swarm
import SwarmApple
#if os(iOS)
import UIKit
#endif

/// What the screens show, and the conversation.
@Observable @MainActor final class Cooking {
    private(set) var recipes: [Kitchen.Entry] = []
    private(set) var open: Kitchen.Entry?
    private(set) var timers: [KitchenTimer] = []
    var problem: String?
    let voice = LiveVoice(world.chat("kitchen", with: cook), locale: english, ears: headset, mouth: headset)

    /// Speaks when no conversation is on.
    private let mouth = AppleMouth(locale: english)
    private var isStarting = false
    /// The conversation was ended by the phone, such as for a call, and begins again afterwards.
    private var goesOnLater = false

    func refresh() async {
        do {
            recipes = try await kitchen.recipes()
            timers = try await kitchen.timers()
        } catch { problem = "Your recipes can't be read: \(error.localizedDescription)" }
        open = try? await kitchen.current()
        #if os(iOS)
        // Nobody touches the screen with dough on their hands.
        UIApplication.shared.isIdleTimerDisabled = voice.isOn || !timers.isEmpty
        #endif
    }

    private func change(_ body: () async throws -> Void) async {
        do { try await body() } catch { problem = "\(error)" }
        await refresh()
    }

    /// Returns why it couldn't be added.
    func add(_ text: String) async -> String? {
        do { try await kitchen.add(text) } catch { return "\(error)" }
        await refresh()
        return nil
    }

    func remove(_ ids: [String]) async { await change { for id in ids { try await kitchen.remove(id) } } }
    func choose(_ id: String) async { await change { try await kitchen.open(id) } }

    func cancel(_ timer: KitchenTimer) async {
        await change { try await kitchen.removeTimer(timer.id) }
        await NotificationAlarms().cancel(timer)
    }

    // MARK: The conversation

    func start() async {
        guard !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        await NotificationAlarms.askOnce()
        // One that is ending needs a moment.
        for _ in 0 ..< 40 where voice.isOn { try? await Task.sleep(for: .milliseconds(50)) }
        guard !voice.isOn else { return }
        headset.reset()
        headset.press(greeting)
        voice.start()
    }

    func stop() {
        goesOnLater = false
        voice.stop()
    }

    func breakOff() {
        guard voice.isOn else { return }
        voice.stop()
        goesOnLater = true
    }

    func goOn() async {
        guard goesOnLater else { return }
        goesOnLater = false
        await start()
    }

    /// A button does what the word does.
    func press(_ command: String) async {
        if voice.isOn { return headset.press(command) }
        await change { _ = try await kitchen.move(understand(command)) }
    }

    // MARK: Timers

    /// Runs for as long as the app is open.
    func watchTimers() async {
        await ringTimers(of: kitchen, ringing: { timer in
            AudioServicesPlayAlertSound(1005)
            await NotificationAlarms().cancel(timer)
        }, say: { [weak self] text in await self?.say(text) ?? "" })
    }

    private func say(_ text: String) async -> String {
        defer { Task { await refresh() } }
        if voice.isOn { return (try? await voice.say(text)) ?? "" }
        #if os(iOS)
        // Also heard when the phone is set to silent.
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: .duckOthers)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        let said = (try? await mouth.say(text)) ?? ""
        #if os(iOS)
        if !voice.isOn { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        #endif
        return said
    }
}
