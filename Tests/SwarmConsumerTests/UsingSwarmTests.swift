#if SWARM_MACROS
import Foundation
import Swarm
import SwarmTesting
import Testing

/// The code of USING_SWARM.md, run. Change both together.
struct UsingSwarmTests {
    actor NoteBook {
        private(set) var notes: [String] = []

        func add(_ note: String) {
            notes.append(note)
        }
    }

    @Tool("Saves a note for the user")
    struct SaveNoteTool {
        let notebook: NoteBook

        @Parameter("The text of the note")
        var text: String

        func execute() async throws -> String {
            await notebook.add(text)
            return "Saved."
        }
    }

    func makeAssistant(provider: any InferenceProvider, notebook: NoteBook) throws -> Agent {
        try Agent(
            "You help the user keep notes. Use save_note to save one.",
            configuration: .default.name("Notes"),
            inferenceProvider: provider
        ) {
            SaveNoteTool(notebook: notebook)
        }
    }

    @Test func savesANote() async throws {
        let notebook = NoteBook()
        let model = ScriptedProvider(
            .toolCall("save_note", ["text": "Buy milk"]),
            .text("Saved it.")
        )
        let agent = try makeAssistant(provider: model, notebook: notebook)

        let reply = try await Conversation(with: agent).send("Remember to buy milk.")

        #expect(reply.output == "Saved it.")
        #expect(await notebook.notes == ["Buy milk"])
        #expect(await model.requests.first?.text.contains("buy milk") == true)
    }

    @Test("The streaming loop sees the tool, the tokens and the result")
    func streams() async throws {
        let model = ScriptedProvider(.toolCall("save_note", ["text": "Buy milk"]), .text("Saved it."))
        let conversation = Conversation(with: try makeAssistant(provider: model, notebook: NoteBook()))
        var seen: [String] = []

        for try await event in conversation.stream("Remember to buy milk.") {
            switch event {
            case .output(.token(let text)):
                seen.append(text)
            case .tool(.started(let call)):
                seen.append("[\(call.toolName)]")
            case .lifecycle(.completed(let result)):
                seen.append("= \(result.output)")
            default:
                break
            }
        }

        #expect(seen.first == "[save_note]")
        #expect(seen.dropFirst().dropLast().joined() == "Saved it.")
        #expect(seen.last == "= Saved it.")
    }

    @Test("A blank message fails before the guardrails run")
    func blankInput() async throws {
        let agent = try Agent(
            "Help.",
            inferenceProvider: ScriptedProvider("unused"),
            inputGuardrails: [InputGuard.notEmpty()]
        )
        await #expect {
            try await Conversation(with: agent).send("  ")
        } throws: { error in
            if case AgentError.invalidInput = error { true } else { false }
        }
    }

    @Test("A chat goes on after a restart, and the old messages are in the session")
    func restart() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("swarm-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = ScriptedProvider("Hello Ada.", "You are Ada.")
        let agent = try Agent("Help.", inferenceProvider: model)

        try await Conversation(with: agent, session: FileSession(sessionId: "chat", directory: folder))
            .send("I am Ada.")
        let session = FileSession(sessionId: "chat", directory: folder)
        let conversation = Conversation(with: agent, session: session)

        #expect(await conversation.messages.isEmpty)
        #expect(try await session.getAllItems().map(\.content) == ["I am Ada.", "Hello Ada."])
        try await conversation.send("Who am I?")
        #expect(await model.requests.last?.text.contains("I am Ada.") == true)
    }
}
#endif
