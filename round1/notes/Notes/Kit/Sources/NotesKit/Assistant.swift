import Foundation
import Observation
import Swarm

/// The one World of the app. Tests use the same one with a written model, so what they check is what the phone runs.
///
/// Nothing may leave the phone: with a model that isn't on the device, `check` finds a problem and no message is answered.
public func assistantWorld(model: any Model, notes: NoteBook, store: any RunStore) -> World {
    World("phone", models: [.small: model, .standard: model], mayReach: .nowhere, store: store)
        .providing(searchNotes) { text in try await notes.found(text) }
        .providing(readNote) { page in try await notes.read(page) }
        .learning(preferences)
}

/// The chat with the assistant, and what it remembers, as the screens show them.
@Observable @MainActor public final class Assistant {
    public struct Entry: Sendable, Hashable, Identifiable {
        public enum Who: Sendable { case person, assistant, problem }
        public let id: Int
        public let who: Who
        public let text: String
    }

    public private(set) var entries: [Entry] = []
    /// The answer so far, while it is being written.
    public private(set) var writing = ""
    public private(set) var isBusy = false
    /// Why there is no answer yet. ``carryOn()`` tries again.
    public private(set) var problem: String?
    /// The newest first.
    public private(set) var remembered: [Preference] = []

    private let world: World
    private let chat: Chat

    public init(in world: World) {
        self.world = world
        chat = world.chat("assistant", with: notesAssistant)
    }

    /// Shows what was said before, and finishes an answer that was open when the app last closed.
    public func carryOn() async { await follow { $0.carryOn() } }

    public func send(_ text: String) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isBusy else { return }
        // Shown at once. Its saved line takes its place when the answer is there.
        entries.append(Entry(id: (entries.last?.id ?? 0) + 1, who: .person, text: text))
        await follow { $0.send(text) }
    }

    private func follow(_ begin: (Chat) -> AsyncThrowingStream<Chat.Update, any Error>) async {
        guard !isBusy else { return }
        isBusy = true
        problem = nil
        defer { isBusy = false; writing = "" }
        do {
            if entries.isEmpty { try await load() }
            for try await update in begin(chat) {
                switch update {
                case .text(let soFar): writing = soFar
                case .done: break
                case .paused(let why): problem = why
                // The assistant has no tool that changes anything. Give a new one a card with a yes and a no here.
                case .question: problem = "This needs a yes, which this screen can't ask for yet"
                }
            }
        } catch is Failure {
            // It is saved as a line of the chat.
        } catch {
            problem = "\(error)"
        }
        do { try await load() } catch { problem = "\(error)" }
    }

    private func load() async throws {
        entries = try await chat.lines().compactMap { line in
            switch line.fact {
            case .person(let message): Entry(id: line.number, who: .person, text: message.text)
            case .agent(let text, _): Entry(id: line.number, who: .assistant, text: text)
            case .failed(let failure, _): Entry(id: line.number, who: .problem, text: failure.problem)
            default: nil
            }
        }
    }

    // MARK: What it remembers

    public func refreshRemembered() async {
        do { remembered = try await world.remembered(preferences) } catch { problem = "\(error)" }
    }

    /// Saves a wish the person wrote or corrected. With another topic it takes the old one's place.
    public func remember(_ preference: Preference, insteadOf old: Preference? = nil) async {
        do {
            if let old, old.topic.lowercased() != preference.topic.lowercased() {
                try await again { try await world.forget(preferences, old) }
            }
            try await world.remember(preferences, preference)
        } catch { problem = "\(error)" }
        await refreshRemembered()
    }

    /// Also clears the chat lines it was learned from.
    public func forget(_ preference: Preference) async {
        do {
            try await again { try await world.forget(preferences, preference) }
            try await load()
        } catch { problem = "\(error)" }
        await refreshRemembered()
    }

    /// Deletes the chat, everything remembered and every saved run. The notes stay.
    public func forgetEverything() async {
        guard !isBusy else { return }
        do {
            try await again { try await world.forget(.owner) }
            try await load()
        } catch { problem = "\(error)" }
        await refreshRemembered()
    }

    /// Swarm looks for facts and tidies up in the background after an answer. When it deletes the same files at the same
    /// moment, forgetting fails with a file error. Forgetting twice does no harm, so it is simply done again.
    private func again(_ body: () async throws -> Void) async throws {
        for _ in 0 ..< 10 {
            do { return try await body() } catch { try await Task.sleep(for: .milliseconds(100)) }
        }
        try await body()
    }
}
