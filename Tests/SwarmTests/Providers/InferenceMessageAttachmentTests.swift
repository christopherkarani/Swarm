// InferenceMessageAttachmentTests.swift
// SwarmTests
//
// Additive attachments stay off the text prompt unless capability-gated.

import Foundation
@testable import Swarm
import Testing

@Suite("InferenceMessage Attachments")
struct InferenceMessageAttachmentTests {
    private let pcm = Data([0x01, 0x02, 0x03, 0x04])

    private var audioAttachment: InferenceMessage.Attachment {
        InferenceMessage.Attachment(
            id: "utt-1",
            kind: .audio,
            mimeType: "audio/wav",
            data: pcm
        )
    }

    @Test("envelope token counting ignores attachment bytes")
    func envelopeTokenCountingIgnoresAttachmentBytes() async {
        let short = InferenceMessage.user("hi", attachments: [audioAttachment])
        let fitted = await ContextWindow.fit(
            messages: [short],
            policy: ContextWindow.Policy(
                maxTokens: 20,
                protectLeadingSystem: false,
                alwaysKeepLast: true
            ),
            countTokens: { $0.count }
        )

        #expect(fitted.count == 1)
        #expect(fitted[0].content == "hi")
        #expect(fitted[0].attachments == [audioAttachment])
    }

    @Test("codec omits audio unless multimodalAudio is advertised")
    func codecOmitsAudioWithoutCapability() throws {
        let message = InferenceMessage.user("hi", attachments: [audioAttachment])
        let omitted = OpenAICompatibleCodec.encodeMessage(message)
        let included = OpenAICompatibleCodec.encodeMessage(
            message,
            capabilities: [.multimodalAudio]
        )

        #expect(omitted.content == .text("hi"))
        let data = try OpenAICompatibleWire.encode(included)
        let decoded = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let parts = decoded?["content"] as? [[String: Any]]
        #expect(parts?.contains { $0["type"] as? String == "text" } == true)
        #expect(parts?.contains { $0["type"] as? String == "input_audio" } == true)
        let audio = parts?.first { $0["type"] as? String == "input_audio" }
        let payload = audio?["input_audio"] as? [String: Any]
        #expect(payload?["data"] as? String == pcm.base64EncodedString())
        #expect(payload?["format"] as? String == "wav")
    }

    @Test("VoiceSession rejects audio attachments without the capability")
    func voiceSessionRejectsUngatedAudio() async throws {
        let voice = VoiceSession(
            agent: MockAgentRuntime(streamTokens: ["Hi."]),
            speechToText: MockSpeechToText(),
            textToSpeech: MockTextToSpeech()
        )

        await #expect(throws: VoiceError.self) {
            try await voice.respond(to: "hi", attachments: [audioAttachment])
        }
    }
}
