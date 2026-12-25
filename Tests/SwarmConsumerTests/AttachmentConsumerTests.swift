import Foundation
import Swarm
import SwarmTesting
import Testing

private struct ClockTool: AnyJSONTool {
    let name = "clock"
    let description = "Tells the time"
    let parameters: [ToolParameter] = []

    func execute(arguments _: [String: SendableValue]) async throws -> SendableValue {
        .string("noon")
    }
}

private struct Silence: SpeechToText, TextToSpeech {
    func start() -> AsyncThrowingStream<SpeechTranscript, any Error> {
        AsyncThrowingStream { $0.finish() }
    }

    func speak(_: String) async throws {}
    func stop() async {}
}

@Suite("Attachments from an app's point of view")
struct AttachmentConsumerTests {
    private let audio = InferenceMessage.Attachment(id: "a", kind: .audio, mimeType: "audio/wav", data: Data([1]))
    private let image = InferenceMessage.Attachment(id: "i", kind: .image, mimeType: "image/png", data: Data([2]))

    private func model(_ capability: InferenceProviderCapabilities, _ replies: ScriptedProvider.Reply...) -> ScriptedProvider {
        ScriptedProvider(
            replies: replies,
            capabilities: [.conversationMessages, .nativeToolCalling, .streamingToolCalls, .emptyToolLists, capability]
        )
    }

    @Test("A spoken turn with audio uses the agent's instructions, tools and session")
    func voiceAudioGoesThroughTheAgent() async throws {
        let model = model(.multimodalAudio, .toolCall("clock"), "It is noon.")
        let session = InMemorySession()
        let voice = VoiceSession(
            agent: try Agent("Answer in one sentence.", inferenceProvider: model) { ClockTool() },
            speechToText: Silence(),
            textToSpeech: Silence(),
            session: session
        )

        let turn = try await voice.respond(to: "What time is it?", attachments: [audio])

        #expect(turn.agentResult.output == "It is noon.")
        #expect(turn.spokenUtterances == ["It is noon."])
        let requests = await model.requests
        #expect(requests.count == 2)
        for request in requests {
            #expect(request.systemText.contains("Answer in one sentence."))
            #expect(request.tools.map(\.name) == ["clock"])
            #expect(request.messages.first { $0.role == .user }?.attachments == [audio])
        }
        #expect(try await session.getAllItems().first?.content == "What time is it?")
    }

    @Test("An agent sends images with this input only")
    func imagesBelongToOneTurn() async throws {
        let model = model(.multimodalImages, "A cat.", "You're welcome.")
        let agent = try Agent("Describe pictures.", inferenceProvider: model)
        let session = InMemorySession()

        _ = try await agent.run("What is this?", attachments: [image], session: session)
        _ = try await agent.run("Thanks", session: session)

        let requests = await model.requests
        #expect(requests[0].messages.map(\.attachments) == [[], [image]])
        #expect(requests[1].messages.flatMap(\.attachments).isEmpty)
    }

    @Test("A provider that would skip the attachment fails the run first")
    func unreadableAttachment() async throws {
        let model = model(.multimodalAudio, "Never sent")
        let agent = try Agent("Describe pictures.", inferenceProvider: model)

        await #expect(throws: AgentError.invalidInput(reason: "The inference provider can't read image attachments")) {
            try await agent.run("What is this?", attachments: [image])
        }
        #expect(await model.requests.isEmpty)
    }
}
