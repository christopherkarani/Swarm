import AVFAudio
import CookKit
import Foundation
import Observation
import Swarm
import SwarmApple

/// The kitchen and the conversation in it, for the screen.
@Observable @MainActor final class Cooking {
    enum Phase: Equatable { case off, listening, hearing(String), thinking, speaking(String), problem(String) }

    private(set) var phase = Phase.off
    private(set) var now = Kitchen(recipes: [], open: nil, step: 0, timers: [])
    private(set) var problem: String? = kitchenProblem
    private var voice: KitchenVoice?
    private var chat: VoiceChat?
    private var talking: Task<Void, Never>?
    /// The person wants it to listen, also after a phone call or a look at another app.
    private var isWanted = false

    var isOn: Bool { talking != nil }

    /// Keeps the screen up to date. Runs as long as the screen is there.
    func follow() async {
        for await _ in await kitchen.changes() { now = await kitchen.look() }
    }

    // MARK: Talking

    func start() {
        isWanted = true
        guard talking == nil else { return }
        // It understands commands in English.
        let locale = Locale.current.language.languageCode == .english ? Locale.current : Locale(identifier: "en-US")
        let voice = KitchenVoice(ears: AppleEars(locale: locale), mouth: AppleMouth(locale: locale), opening: { greeting(await kitchen.look()) }) { [weak self] text in
            Task { @MainActor in self?.phase = .hearing(text) }
        }
        let chat = VoiceChat(world.chat("kitchen", with: cookAlong), ears: voice, mouth: voice)
        self.voice = voice
        self.chat = chat
        phase = .listening
        talking = Task {
            await NotificationAlarm.askToRing()
            let bell = Task { try await ringing(kitchen, voice) }
            var failure: String?
            do {
                for try await update in chat.start() { show(update) }
            } catch { failure = (error as? Failure)?.description ?? error.localizedDescription }
            bell.cancel()
            voice.stop()
            // Another one may have begun meanwhile.
            guard self.voice === voice else { return }
            phase = failure.map(Phase.problem) ?? .off
            (talking, self.voice, self.chat) = (nil, nil, nil)
        }
    }

    func stop() {
        isWanted = false
        end()
    }

    private func end() {
        let chat = chat, voice = voice
        talking?.cancel()
        (talking, self.voice, self.chat) = (nil, nil, nil)
        phase = .off
        voice?.stop()
        Task { await chat?.stop() }
    }

    /// The microphone stops when the app leaves the screen. The greeting then says where they were.
    func appIsActive(_ isActive: Bool) {
        if isActive { if isWanted { start() } } else if isOn { end() }
    }

    /// After a phone call or Siri had the microphone.
    func followInterruptions() async {
        #if os(iOS)
        for await note in NotificationCenter.default.notifications(named: AVAudioSession.interruptionNotification) {
            let kind = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            if kind == .began, isOn { end() }
            if kind == .ended, isWanted { start() }
        }
        #endif
    }

    private func show(_ update: VoiceChat.Update) {
        switch update {
        case .listening: phase = .listening
        case .hearing(let text): phase = .hearing(text)
        case .thinking: phase = .thinking
        case .speaking(let text): phase = .speaking(text)
        case .problem(let text): phase = .problem(text)
        // Nothing here asks for a yes.
        case .asking, .waited: break
        }
    }

    // MARK: Tapping

    func open(_ recipe: String) { change { try await kitchen.go(to: Place(recipe: recipe, step: self.now.recipes.first { $0.id == recipe }?.step ?? 0)) } }

    /// The buttons do what the voice does, and read the step too.
    func go(to step: Int) {
        guard let recipe = now.open else { return }
        change {
            let now = try await kitchen.go(to: Place(recipe: recipe.id, step: step))
            guard let voice = self.voice else { return }
            voice.stop()
            Task { try? await voice.callOut(reading(now)) }
        }
    }

    func stopTimer(_ id: String) { change { try await kitchen.stop([id]) } }
    func save(_ recipe: Recipe) { change { try await kitchen.save(recipe) } }
    func remove(_ id: String) { change { try await kitchen.remove(id) } }
    func dismissProblem() { problem = nil }

    private func change(_ body: @escaping @MainActor () async throws -> Void) {
        Task { do { try await body() } catch { problem = (error as? Failure)?.problem ?? error.localizedDescription } }
    }
}
