#if os(macOS)
import AVFAudio
import Foundation
import Speech
import Swarm
@testable import SwarmApple
import Testing

/// What Apple's speech recognition sends, without any sound.
struct UtteranceTests {
    /// When it is made to settle a short word, Apple's last result can be only its full stop.
    @Test func keepsAWordThatSettlesAsAFullStop() async {
        let utterance = Utterance(), start = Date()
        #expect(await utterance.take("Yes", isFinal: false, now: start) == [.began, .part("Yes")])
        #expect(await utterance.quiet(for: 0.7, now: start + 0.7) == .settle)
        _ = await utterance.take("Yes.", isFinal: false, now: start + 0.75)
        #expect(await utterance.take(".", isFinal: true, now: start + 0.8) == [.part("Yes.")])
        #expect(await utterance.quiet(for: 0.7, now: start + 0.85) == .done("Yes."))
    }

    @Test func aNewWordIsSpeaking() async {
        let utterance = Utterance(), start = Date()
        _ = await utterance.take("We need", isFinal: false, now: start)
        #expect(await utterance.quiet(for: 0.7, now: start + 0.7) == .settle)
        _ = await utterance.take("We need milk", isFinal: false, now: start + 0.75)
        #expect(await utterance.quiet(for: 0.7, now: start + 0.8) == .nothing)
    }
}

/// Needs no microphone and makes no sound: `SWARM_TEST_VOICE=1 swift test --filter AppleVoiceTests`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SWARM_TEST_VOICE"] != nil))
struct AppleVoiceTests {
    private static let english = Locale(identifier: "en_US")

    /// The language is never downloaded for a test.
    private static func hasLanguage() async -> Bool {
        let transcriber = SpeechTranscriber(locale: english, preset: .progressiveTranscription)
        do { return try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) == nil } catch { return false }
    }

    @Test(.enabled("The speech language isn't on this Mac") { await hasLanguage() }, .timeLimit(.minutes(1)))
    func hearsTwoUtterances() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("swarm-voice-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (file, ends) = try Self.speech(["We need milk", "Yes"], pause: 2, in: folder)

        var heard: [(Heard, Double)] = []
        let stream = try await AppleEars(file: file, locale: Self.english).listen()
        let start = ContinuousClock.now
        for try await one in stream {
            let at = (ContinuousClock.now - start) / .seconds(1)
            heard.append((one, at))
            print(String(format: "%.2f s", at), one)
            if heard.count(where: { if case .all = $0.0 { true } else { false } }) == 2 { break }
        }

        var number = 0, sawBegan = false, sawPart = false
        for (one, at) in heard {
            switch one {
            case .began: sawBegan = true
            case .part: sawPart = true
            case .all(let text):
                print(String(format: "\"%@\" came %.2f s after the speech ended", text, at - ends[number]))
                #expect(sawBegan && sawPart)
                #expect(text.lowercased().contains(["milk", "yes"][number]))
                (number, sawBegan, sawPart) = (number + 1, false, false)
            }
        }
        #expect(number == 2)
    }

    /// Without a sound output, such as with the lid closed, nothing is ever said, and this ends with an empty text.
    @Test(.timeLimit(.minutes(1))) func saysAllOfIt() async throws {
        let text = "The milk is on the list.", mouth = AppleMouth(locale: Self.english, volume: 0)
        #expect(try await mouth.say(text) == text)
    }

    @Test(.timeLimit(.minutes(1))) func saysOnlyTheBeginningWhenStopped() async throws {
        let mouth = AppleMouth(locale: Self.english, volume: 0)
        let text = "There is milk on the list, and bread, and butter, and eggs, and apples, and everything else that you asked me for this morning."
        async let said = mouth.say(text)
        try await Task.sleep(for: .seconds(1))
        mouth.stop()
        let beginning = try await said
        print("Said before the stop: \"\(beginning)\"")
        #expect(text.hasPrefix(beginning) && !beginning.isEmpty && beginning.count < text.count / 2)
        // The end of the first one comes late, and doesn't end the second.
        #expect(try await mouth.say("And more.") == "And more.")
    }

    /// One file with every text, and the second at which the sound of each ends.
    private static func speech(_ texts: [String], pause: Double, in folder: URL) throws -> (URL, [Double]) {
        var samples: [Float] = [], ends: [Double] = [], rate = 0.0
        for (number, text) in texts.enumerated() {
            let one = folder.appendingPathComponent("\(number).wav")
            let say = Process()
            say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            say.arguments = ["-v", "Samantha", "-o", one.path, "--data-format=LEF32@22050", text]
            try say.run()
            say.waitUntilExit()
            let file = try AVAudioFile(forReading: one)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
            try file.read(into: buffer)
            let words = Array(UnsafeBufferPointer(start: try #require(buffer.floatChannelData)[0], count: Int(buffer.frameLength)))
            let last = try #require(words.lastIndex { abs($0) > 0.01 })
            rate = file.processingFormat.sampleRate
            if number > 0 { samples += [Float](repeating: 0, count: Int(pause * rate)) }
            samples += words[...last]
            ends.append(Double(samples.count) / rate)
        }
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
        buffer.frameLength = AVAudioFrameCount(samples.count)
        try #require(buffer.floatChannelData)[0].update(from: samples, count: samples.count)
        let whole = folder.appendingPathComponent("whole.wav")
        try AVAudioFile(forWriting: whole, settings: format.settings).write(from: buffer)
        return (whole, ends)
    }
}
#endif
