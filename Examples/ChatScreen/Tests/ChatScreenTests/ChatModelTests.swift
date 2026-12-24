import ChatScreen
import Foundation
import Swarm
import SwarmTesting
import Testing

@MainActor
struct ChatModelTests {
    @Test("Shows the message and the reply")
    func reply() async throws {
        let model = try ChatModel(
            agent: Agent("Help.", inferenceProvider: ScriptedProvider("Hello Ada.")),
            session: InMemorySession()
        )

        model.send(" I am Ada. ")
        #expect(model.isReplying)
        await model.finishReply()

        #expect(model.messages.map(\.text) == ["I am Ada.", "Hello Ada."])
        #expect(!model.isReplying)
        #expect(model.problem == nil)
    }

    @Test("A failed reply can be sent again")
    func retry() async throws {
        let provider = ScriptedProvider(.failure(URLError(.notConnectedToInternet)), .text("Hello Ada."))
        let model = try ChatModel(agent: Agent("Help.", inferenceProvider: provider), session: InMemorySession())

        model.send("I am Ada.")
        await model.finishReply()
        #expect(model.problem != nil)

        model.retry()
        await model.finishReply()

        #expect(model.messages.map(\.text) == ["I am Ada.", "Hello Ada."])
        #expect(model.problem == nil)
        let sent = await provider.requests.last?.messages.filter { $0.role == .user }.map(\.content)
        #expect(sent == ["I am Ada."])
    }

    @Test("Stopping a reply leaves the message, ready to send again")
    func stop() async throws {
        let model = try ChatModel(
            agent: Agent("Help.", inferenceProvider: ScriptedProvider("Hello Ada.")),
            session: InMemorySession()
        )

        model.send("I am Ada.")
        model.stop()
        await model.finishReply()

        #expect(model.messages.map(\.text) == ["I am Ada."])
        #expect(model.problem == "The reply was stopped.")
    }

    @Test("A restart brings the chat back")
    func restart() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("chat-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let agent = try Agent("Help.", inferenceProvider: ScriptedProvider("Hello Ada."))
        let first = ChatModel(agent: agent, session: FileSession(sessionId: "chat", directory: folder))
        first.send("I am Ada.")
        await first.finishReply()

        let second = ChatModel(agent: agent, session: FileSession(sessionId: "chat", directory: folder))
        await second.load()

        #expect(second.messages.map(\.text) == ["I am Ada.", "Hello Ada."])
    }
}
