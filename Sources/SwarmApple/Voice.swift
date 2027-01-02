#if canImport(Speech) && canImport(AVFAudio) && canImport(SwiftUI)
import AVFAudio
import Foundation
import Speech
import Swarm
import SwiftUI

/// Listens with Apple's speech recognition, on the device.
///
/// The app needs `NSMicrophoneUsageDescription` in its Info.plist.
public final class AppleEars: Ears {
    private let locale: Locale
    private let pause: Double
    /// Nil is the microphone.
    private let file: URL?

    /// - Parameters:
    ///   - locale: The language that is spoken.
    ///   - pause: Seconds of silence after which the person is done.
    public init(locale: Locale = .current, pause: Double = 0.7) {
        self.locale = locale
        self.pause = pause
        file = nil
    }

    /// For tests: hears this audio file as fast as it was spoken, and silence after it. It needs no permission.
    package init(file: URL, locale: Locale, pause: Double = 0.7) {
        self.locale = locale
        self.pause = pause
        self.file = file
    }

    /// Writes down what is said in a sound file, on the device, such as a voice memo. Needs no permission.
    public static func words(in file: URL, locale: Locale = .current) async throws -> String {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw Failure(problem: "Apple's speech recognition doesn't know \(locale.identifier) on this device")
        }
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) { try await request.downloadAndInstall() }
        let sound = try AVAudioFile(forReading: file), analyzer = SpeechAnalyzer(modules: [transcriber])
        let reading = Task {
            var text = ""
            for try await result in transcriber.results { text += String(result.text.characters) }
            return text
        }
        do {
            if let end = try await analyzer.analyzeSequence(from: sound) {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            return try await reading.value.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            reading.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }

    public func listen() async throws -> AsyncThrowingStream<Heard, any Error> {
        if file == nil {
            guard await AVAudioApplication.requestRecordPermission() else { throw Failure(problem: "The microphone isn't allowed", fix: "Allow it in Settings") }
        }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw Failure(problem: "Apple's speech recognition doesn't know \(locale.identifier) on this device")
        }
        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        // The first time, the language is downloaded.
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) { try await request.downloadAndInstall() }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw Failure(problem: "Speech recognition isn't ready on this device")
        }
        #if os(iOS)
        if file == nil {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)
        }
        #endif
        let (sound, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let take: @Sendable (AVAudioPCMBuffer) -> Void = { feed.yield(AnalyzerInput(buffer: $0)) }
        let source: any SoundSource = if let file { try Recording(file, format, take) } else { try Microphone(format, take) }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        try await analyzer.start(inputSequence: sound)
        try source.start()

        let (stream, send) = AsyncThrowingStream.makeStream(of: Heard.self)
        let utterance = Utterance()
        let reading = Task {
            do {
                for try await result in transcriber.results {
                    for heard in await utterance.take(String(result.text.characters), isFinal: result.isFinal) { send.yield(heard) }
                }
                send.finish()
            } catch { send.finish(throwing: error) }
        }
        let waiting = Task { [pause] in
            while !Task.isCancelled {
                try await Task.sleep(for: .milliseconds(50))
                switch await utterance.quiet(for: pause) {
                case .nothing: break
                // The words may still change. This makes Apple settle them.
                case .settle: try? await analyzer.finalize(through: nil)
                case .done(let text): send.yield(.all(text))
                }
            }
        }
        send.onTermination = { _ in
            reading.cancel()
            waiting.cancel()
            source.stop()
            feed.finish()
            Task { await analyzer.cancelAndFinishNow() }
        }
        return stream
    }
}

/// Puts the pieces of one utterance together, and notices when it is over.
actor Utterance {
    enum Quiet: Equatable { case nothing, settle, done(String) }
    private var settled = "", open = ""
    private var changed = Date()
    private var asked = false

    func take(_ text: String, isFinal: Bool, now: Date = Date()) -> [Heard] {
        let isNew = settled.isEmpty && open.isEmpty
        let before = letters(settled + open)
        if isFinal {
            // For a short word that it was made to settle, Apple may send only the full stop.
            settled += letters(text).isEmpty && !letters(open).isEmpty ? open : text
            open = ""
        } else { open = text }
        // Settling words isn't speaking.
        if !isFinal, letters(settled + open) != before { changed = now; asked = false }
        let all = (settled + open).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !all.isEmpty else { settled = ""; open = ""; return [] }
        return (isNew ? [.began] : []) + [.part(all)]
    }

    private func letters(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }

    func quiet(for pause: Double, now: Date = Date()) -> Quiet {
        let since = now.timeIntervalSince(changed)
        guard since >= pause, !(settled.isEmpty && open.isEmpty) else { return .nothing }
        // It waits a second at most for the last words to settle.
        if !open.isEmpty, since < pause + 1 {
            defer { asked = true }
            return asked ? .nothing : .settle
        }
        let all = (settled + open).trimmingCharacters(in: .whitespacesAndNewlines)
        settled = ""
        open = ""
        asked = false
        return .done(all)
    }
}

private protocol SoundSource: Sendable {
    func start() throws
    func stop()
}

/// The microphone, without the sound that the device itself makes, in the format speech recognition wants.
///
/// Unchecked because AVAudioEngine isn't Sendable. It is started and stopped once, and the tap only reads the converter.
private final class Microphone: SoundSource, @unchecked Sendable {
    private let engine = AVAudioEngine()

    init(_ format: AVAudioFormat, _ take: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        try engine.inputNode.setVoiceProcessingEnabled(true)
        let own = engine.inputNode.outputFormat(forBus: 0)
        guard let converter = AVAudioConverter(from: own, to: format) else { throw Failure(problem: "This microphone can't be used") }
        engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: own) { @Sendable buffer, _ in
            if let out = converter.converted(buffer) { take(out) }
        }
        engine.prepare()
    }

    func start() throws { try engine.start() }
    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}

/// An audio file in place of the microphone, in pieces of a tenth of a second, and silence after its end.
///
/// Unchecked because AVAudioFile isn't Sendable. Only the task reads it.
private final class Recording: SoundSource, @unchecked Sendable {
    private let file: AVAudioFile
    private let converter: AVAudioConverter
    private let take: @Sendable (AVAudioPCMBuffer) -> Void
    private let task = Locked<Task<Void, any Error>?>(nil)

    init(_ url: URL, _ format: AVAudioFormat, _ take: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        file = try AVAudioFile(forReading: url)
        guard let converter = AVAudioConverter(from: file.processingFormat, to: format) else { throw Failure(problem: "This file can't be used") }
        self.converter = converter
        self.take = take
    }

    func start() {
        let playing = Task { [self] in
            let clock = ContinuousClock(), size = AVAudioFrameCount(file.processingFormat.sampleRate / 10)
            var next = clock.now
            while !Task.isCancelled {
                guard let piece = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: size) else { return }
                if file.framePosition < file.length {
                    try file.read(into: piece, frameCount: size)
                } else {
                    piece.frameLength = size
                    for part in UnsafeMutableAudioBufferListPointer(piece.mutableAudioBufferList) { memset(part.mData, 0, Int(part.mDataByteSize)) }
                }
                // A microphone gives a piece once it was spoken.
                next += .seconds(Double(piece.frameLength) / file.processingFormat.sampleRate)
                try await clock.sleep(until: next)
                if let out = converter.converted(piece) { take(out) }
            }
        }
        task.with { $0 = playing }
    }

    func stop() { task.with { $0?.cancel() } }
}

extension AVAudioConverter {
    /// This piece of sound in the output format. Nil when nothing came out.
    fileprivate func converted(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let size = AVAudioFrameCount(Double(buffer.frameLength) * outputFormat.sampleRate / inputFormat.sampleRate) + 16
        guard let out = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: size) else { return nil }
        nonisolated(unsafe) var input: AVAudioPCMBuffer? = buffer
        var problem: NSError?
        convert(to: out, error: &problem) { _, status in
            defer { input = nil }
            status.pointee = input == nil ? .noDataNow : .haveData
            return input
        }
        return problem == nil && out.frameLength > 0 ? out : nil
    }
}

/// Speaks with the voices of the device.
public final class AppleMouth: NSObject, Mouth, AVSpeechSynthesizerDelegate {
    private struct State {
        var done: CheckedContinuation<String, Never>?
        var text = ""
        var end = 0
        var utterance: ObjectIdentifier?
        /// When the last word began.
        var moved = Date()
    }

    private let state = Locked(State())
    private let voice: String?
    private let language: String
    private let rate: Float
    private let volume: Float
    /// Unchecked because AVSpeechSynthesizer isn't Sendable. It is only used on the main actor.
    nonisolated(unsafe) private let synthesizer = AVSpeechSynthesizer()

    /// - Parameters:
    ///   - voice: An `AVSpeechSynthesisVoice` identifier. Nil takes the best voice for the language.
    ///   - rate: 0 to 1, where 0.5 is ordinary.
    public convenience init(locale: Locale = .current, voice: String? = nil, rate: Float = AVSpeechUtteranceDefaultSpeechRate) {
        self.init(locale: locale, voice: voice, rate: rate, volume: 1)
    }

    /// For tests: 0 speaks without a sound.
    package init(locale: Locale, voice: String? = nil, rate: Float = AVSpeechUtteranceDefaultSpeechRate, volume: Float) {
        self.voice = voice
        self.rate = rate
        self.volume = volume
        language = locale.identifier(.bcp47)
        super.init()
        synthesizer.delegate = self
    }

    public func say(_ text: String) async throws -> String {
        await withCheckedContinuation { continuation in
            state.with { $0 = State(done: continuation, text: text) }
            Task { @MainActor in
                let utterance = AVSpeechUtterance(string: text)
                utterance.voice = voice.flatMap(AVSpeechSynthesisVoice.init(identifier:)) ?? AVSpeechSynthesisVoice(language: language)
                utterance.rate = rate
                utterance.volume = volume
                // It may have been stopped before it began.
                let isWanted = state.with { state in
                    guard state.done != nil, state.utterance == nil else { return false }
                    state.utterance = ObjectIdentifier(utterance)
                    state.moved = Date()
                    return true
                }
                guard isWanted else { return }
                synthesizer.speak(utterance)
                await watch(utterance)
            }
        }
    }

    /// Ends one that makes no progress. Without a sound output, as with a Mac's lid closed, Apple never says that it ended.
    @MainActor private func watch(_ utterance: AVSpeechUtterance) async {
        let id = ObjectIdentifier(utterance), whole = 5 + 0.15 * Double(utterance.speechString.count)
        while true {
            try? await Task.sleep(for: .milliseconds(500))
            let isStuck: Bool? = state.with { state in
                guard state.done != nil, state.utterance == id else { return nil }
                // Some voices never report their words.
                return Date().timeIntervalSince(state.moved) > (state.end > 0 ? 5 : whole)
            }
            guard let isStuck else { return }
            if isStuck {
                finish(id, all: false)
                _ = synthesizer.stopSpeaking(at: .immediate)
                return
            }
        }
    }

    public func stop() {
        finish(nil, all: false)
        Task { @MainActor in _ = synthesizer.stopSpeaking(at: .immediate) }
    }

    /// With an utterance, only if that one is still being spoken: news about an older one can come late.
    private func finish(_ utterance: ObjectIdentifier?, all: Bool) {
        let (done, heard) = state.with { state -> (CheckedContinuation<String, Never>?, String) in
            guard utterance == nil || utterance == state.utterance else { return (nil, "") }
            defer { state.done = nil }
            let text = state.text as NSString
            return (state.done, all ? state.text : text.substring(to: min(state.end, text.length)))
        }
        done?.resume(returning: heard)
    }

    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance: AVSpeechUtterance) {
        // The word before this one was heard to its end.
        let id = ObjectIdentifier(utterance)
        state.with { state in
            guard state.utterance == id else { return }
            state.end = range.location
            state.moved = Date()
        }
    }

    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { finish(ObjectIdentifier(utterance), all: true) }

    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { finish(ObjectIdentifier(utterance), all: false) }
}

/// A spoken chat on a screen.
///
/// ```swift
/// @State private var voice = LiveVoice(world.chat("kitchen", with: helper), yesBySpeech: [addToList])
/// VoiceButton(voice)
/// ```
@Observable @MainActor public final class LiveVoice {
    public enum Phase: Sendable, Hashable { case off, listening, hearing(String), thinking, speaking(String), problem(String) }
    public private(set) var phase = Phase.off
    /// Needs a tap. ``answer(_:)`` gives it.
    public private(set) var question: Question?
    /// Seconds from the end of a question to the first sound, for each answer.
    public private(set) var waits: [Double] = []
    private let make: @Sendable () -> VoiceChat
    private var voice: VoiceChat?
    private var task: Task<Void, Never>?

    /// - Parameters:
    ///   - yesBySpeech: Changes for which a spoken yes is enough.
    ///   - ears: Apple's, unless you have others.
    public init(
        _ chat: Chat, yesBySpeech: [any AnyTool] = [], words: VoiceChat.Words = .init(), locale: Locale = .current,
        ears: (any Ears)? = nil, mouth: (any Mouth)? = nil
    ) {
        make = { VoiceChat(chat, ears: ears ?? AppleEars(locale: locale), mouth: mouth ?? AppleMouth(locale: locale), yesBySpeech: yesBySpeech, words: words) }
    }

    public var isOn: Bool { task != nil }

    public func start() {
        guard task == nil else { return }
        let voice = make()
        self.voice = voice
        phase = .listening
        task = Task {
            do {
                for try await update in voice.start() { show(update) }
                if case .problem = phase {} else { phase = .off }
            } catch { phase = .problem((error as? Failure)?.description ?? "\(error)") }
            task = nil
            self.voice = nil
        }
    }

    public func stop() {
        let voice = voice
        Task { await voice?.stop() }
    }

    /// Says something by itself as soon as nobody is talking, such as that a timer ended. Returns what was heard of it:
    /// nothing when the conversation is off.
    @discardableResult
    public func say(_ text: String) async throws -> String { try await voice?.say(text) ?? "" }

    /// Takes this as if the person had said it, such as from a button. Does nothing when the conversation is off.
    public func hear(_ text: String) {
        let voice = voice
        Task { await voice?.hear(text) }
    }

    public func answer(_ answer: Answer) {
        guard let question, let voice else { return }
        self.question = nil
        Task { await voice.answer(question, answer) }
    }

    private func show(_ update: VoiceChat.Update) {
        switch update {
        case .listening: phase = .listening
        case .hearing(let text): phase = .hearing(text)
        case .thinking:
            phase = .thinking
            question = nil
        case .speaking(let text): phase = .speaking(text)
        case .asking(let question): self.question = question
        case .problem(let text): phase = .problem(text)
        case .waited(let seconds): waits.append(seconds)
        }
    }
}

/// Starts and ends a ``LiveVoice``, and shows what it hears, says and asks.
public struct VoiceButton: View {
    private let voice: LiveVoice
    public init(_ voice: LiveVoice) { self.voice = voice }

    public var body: some View {
        VStack(spacing: 16) {
            if let question = voice.question { QuestionCard(question) { voice.answer($0) } }
            Text(text).multilineTextAlignment(.center).frame(minHeight: 60)
            Button { voice.isOn ? voice.stop() : voice.start() } label: {
                Image(systemName: voice.isOn ? "stop.fill" : "mic.fill").font(.largeTitle).padding(24)
            }
            .buttonStyle(.borderedProminent)
            .clipShape(.circle)
            .accessibilityLabel(voice.isOn ? "Stop talking" : "Talk")
        }
    }

    private var text: String {
        switch voice.phase {
        case .off: ""
        case .listening: "I'm listening"
        case .hearing(let text), .speaking(let text), .problem(let text): text
        case .thinking: "…"
        }
    }
}
#endif
