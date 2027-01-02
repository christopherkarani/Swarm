import Foundation
import Observation
import RecipesKit
import Swarm
import SwarmApple

/// What the screens show, and the conversation.
@Observable @MainActor final class Cooking {
    private(set) var book = Book()
    private(set) var problem: String?
    let voice: LiveVoice
    private let chat = world.chat("cooking", with: cookHelper)
    /// Whether the person wants to talk. Starting takes a moment, and they may leave meanwhile.
    private var isWanted = false
    private var isStarting = false

    init() {
        // The commands are English words.
        let locale = Locale.current.language.languageCode == .english ? Locale.current : Locale(identifier: "en-US")
        let both = CookVoice(ears: AppleEars(locale: locale), mouth: AppleMouth(locale: locale), model: model)
        voice = LiveVoice(chat, words: cookWords, locale: locale, ears: both, mouth: both)
    }

    /// Keeps the screen up to date, also with what was said.
    func follow() async {
        while !Task.isCancelled {
            await look()
            bell.talks(voice.isOn)
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    func announceTimers() async {
        let voice = voice
        await kitchen.announceTimers(bell: bell) { text in try await voice.say(text) }
    }

    /// Runs a change and shows why it failed.
    func change(_ body: @Sendable () async throws -> Void) async {
        do {
            try await body()
            problem = nil
        } catch { problem = "That wasn't saved: \(error.localizedDescription)" }
        await look()
    }

    private func look() async {
        do {
            let now = try await kitchen.book()
            if now != book { book = now }
        } catch { problem = "Your recipes can't be read: \(error.localizedDescription)" }
    }

    // MARK: Talking

    /// Begins to listen, and reads the step the person is at.
    func talk() async {
        isWanted = true
        guard !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        await bell.askPermission()
        // The last conversation may just be ending.
        for _ in 0 ..< 40 where voice.isOn { try? await Task.sleep(for: .milliseconds(50)) }
        // The place and the timers are kept in the kitchen. What was said isn't needed again.
        try? await chat.clear()
        await change { try await kitchen.beginConversation() }
        if isWanted { voice.start() }
    }

    func stopTalking() {
        isWanted = false
        voice.stop()
    }

    /// The same as the spoken word. Without a conversation it moves silently.
    func press(_ word: String, _ order: Order) {
        model.giveUp()
        if voice.isOn { voice.hear(word) } else { Task { await change { try await kitchen.walk(order) } } }
    }
}
