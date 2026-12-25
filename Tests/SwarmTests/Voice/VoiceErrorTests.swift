// VoiceErrorTests.swift
// SwarmTests
//
// Checks the voice configuration defaults.

import Foundation
@testable import Swarm
import Testing

@Suite("Voice Errors", .ephemeralDefaultStores)
struct VoiceErrorTests {
    @Test("VoiceSessionConfiguration defaults match the spec")
    func configurationDefaultsMatchSpec() {
        let configuration = VoiceSessionConfiguration.default

        #expect(configuration.endOfUtteranceSilence == .milliseconds(1200))
        #expect(configuration.minSpeakCharacters == 8)
        #expect(configuration.sentenceTerminators == [".", "!", "?", "\n"])
        #expect(configuration.voiceIdentifier == nil)
        #expect(configuration.speechRate == nil)
        #expect(configuration.installAssetsIfNeeded == false)
        #expect(configuration.bargeInEnabled == false)
    }
}
