// AppleSpeechToText.swift
// Swarm Framework
//
// SpeechAnalyzer + SpeechTranscriber adapter.

#if canImport(Speech) && canImport(AVFoundation)
import AVFoundation
import Foundation
import Speech
import Synchronization

/// On-device speech-to-text using `SpeechAnalyzer` and `SpeechTranscriber`.
///
/// Does not download language assets unless `installAssetsIfNeeded` is `true`.
/// Live capture prefers Apple's input-sequence provider when available, then
/// `AVAudioEngine` plus conversion to `SpeechAnalyzer.bestAvailableAudioFormat`.
@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@available(tvOS, unavailable)
@available(watchOS, unavailable)
public actor AppleSpeechToText: SpeechToText {
    private let configuration: VoiceSessionConfiguration
    /// Set by ``start()`` itself, so a ``stop()`` right after it finds the run.
    private let active = Mutex<AppleSpeechCaptureRun?>(nil)

    /// Creates an Apple speech-to-text adapter.
    public init(configuration: VoiceSessionConfiguration = .default) {
        self.configuration = configuration
    }

    /// Resolves locale and assets without opening the microphone.
    public func prepareForSession() async throws -> Locale {
        try await AppleSpeechPreparation.prepare(
            locale: configuration.locale,
            installAssetsIfNeeded: configuration.installAssetsIfNeeded
        )
    }

    public nonisolated func start() -> AsyncThrowingStream<SpeechTranscript, Error> {
        let session = AppleSpeechCaptureRun()
        active.withLock { $0 = session }
        return StreamHelper.makeTrackedStream { continuation in
            do {
                try await withTaskCancellationHandler {
                    try await session.run(
                        configuration: self.configuration,
                        continuation: continuation
                    )
                } onCancel: {
                    Task { await session.stop() }
                }
                // A stopped run returns without finishing the stream itself.
                continuation.finish()
            } catch let error as VoiceError {
                continuation.finish(throwing: error)
            } catch is CancellationError {
                continuation.finish()
            } catch {
                continuation.finish(throwing: VoiceError.speechFailed(reason: String(describing: error)))
            }
            self.active.withLock { current in
                if current === session { current = nil }
            }
        }
    }

    public func stop() async {
        let session = active.withLock { current in
            defer { current = nil }
            return current
        }
        await session?.stop()
    }
}

// MARK: - Preparation (no microphone)

@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@available(tvOS, unavailable)
@available(watchOS, unavailable)
enum AppleSpeechPreparation {
    static func prepare(locale: Locale, installAssetsIfNeeded: Bool) async throws -> Locale {
        guard SpeechTranscriber.isAvailable else {
            throw VoiceError.assetUnavailable(reason: "SpeechTranscriber is not available on this device.")
        }

        guard let resolved = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw VoiceError.unsupportedLocale(locale.identifier)
        }

        let transcriber = SpeechTranscriber(locale: resolved, preset: .progressiveTranscription)
        let status = await AssetInventory.status(forModules: [transcriber])
        try AppleSpeechAssetMapping.requireInstalled(
            status: AppleSpeechAssetMapping.status(from: status),
            localeIdentifier: resolved.identifier,
            installAssetsIfNeeded: installAssetsIfNeeded
        )

        if status != .installed, installAssetsIfNeeded {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                do {
                    try await request.downloadAndInstall()
                } catch {
                    throw VoiceError.assetUnavailable(reason: error.localizedDescription)
                }
            }
        }

        guard await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) != nil else {
            throw VoiceError.assetUnavailable(reason: "No compatible analyzer audio format.")
        }

        return resolved
    }
}

extension AppleSpeechAssetMapping {
    static func status(from inventory: AssetInventory.Status) -> AppleSpeechAssetStatus {
        switch inventory {
        case .installed:
            .installed
        case .supported:
            .supported
        case .downloading:
            .downloading
        case .unsupported:
            .unsupported
        @unknown default:
            .unknown
        }
    }
}

// MARK: - Capture session

@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@available(tvOS, unavailable)
@available(watchOS, unavailable)
actor AppleSpeechCaptureRun {
    private var analyzer: SpeechAnalyzer?
    private var engine: AVAudioEngine?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultTask: Task<Void, Never>?
    private var silenceTask: Task<Void, Never>?
    private var lastText = ""
    private var finished = false
    /// Also true for a cancelled run whose `stop()` has not arrived yet.
    private var isStopped: Bool { finished || Task.isCancelled }

    func run(
        configuration: VoiceSessionConfiguration,
        continuation: AsyncThrowingStream<SpeechTranscript, Error>.Continuation
    ) async throws {
        // Every await below lets `stop()` in.
        guard !isStopped else { return }
        let locale: Locale
        do {
            locale = try await AppleSpeechPreparation.prepare(
                locale: configuration.locale,
                installAssetsIfNeeded: configuration.installAssetsIfNeeded
            )
            guard !isStopped else { return }
            try await requestMicrophoneAccess()
        } catch {
            // A stopped run just ends, whatever preparing it came to.
            guard !isStopped else { return }
            throw error
        }
        guard !isStopped else { return }

        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = analyzer

        let bestFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
        guard !isStopped else {
            await stop()
            return
        }
        guard let format = bestFormat else {
            throw VoiceError.assetUnavailable(reason: "No compatible analyzer audio format.")
        }

        resultTask = Task {
            await self.pumpResults(
                transcriber: transcriber,
                silence: configuration.endOfUtteranceSilence,
                continuation: continuation
            )
        }

        do {
            if #available(macOS 27.0, iOS 27.0, visionOS 27.0, *) {
                try await startCaptureProvider(analyzer: analyzer, transcriber: transcriber)
            } else {
                try await startEngine(analyzer: analyzer, format: format)
            }
        } catch {
            let wasStopped = isStopped
            await stop()
            guard !wasStopped else { return }
            throw VoiceError.speechFailed(reason: String(describing: error))
        }

        await resultTask?.value
    }

    func stop() async {
        // First, so a start that resumes during the await below sees it.
        finished = true
        silenceTask?.cancel()
        silenceTask = nil
        resultTask?.cancel()
        resultTask = nil
        inputContinuation?.finish()
        inputContinuation = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        if let analyzer {
            await analyzer.cancelAndFinishNow()
        }
        analyzer = nil
    }

    private func requestMicrophoneAccess() async throws {
        #if os(macOS)
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        #else
        let granted = await AVAudioApplication.requestRecordPermission()
        #endif
        if let error = AppleSpeechAuthorization.deniedReason(granted: granted) {
            throw error
        }
    }

    private func pumpResults(
        transcriber: SpeechTranscriber,
        silence: Duration,
        continuation: AsyncThrowingStream<SpeechTranscript, Error>.Continuation
    ) async {
        do {
            for try await result in transcriber.results {
                let text = String(result.text.characters)
                if !text.isEmpty {
                    lastText = text
                }
                continuation.yield(SpeechTranscript(text: text, isFinal: result.isFinal))
                resetSilenceTimer(silence: silence, continuation: continuation)
                if result.isFinal {
                    await finishListen(continuation: continuation, emitFinal: false)
                    return
                }
            }
            await finishListen(continuation: continuation, emitFinal: true)
        } catch is CancellationError {
            continuation.finish()
        } catch {
            continuation.finish(throwing: VoiceError.speechFailed(reason: String(describing: error)))
        }
    }

    private func resetSilenceTimer(
        silence: Duration,
        continuation: AsyncThrowingStream<SpeechTranscript, Error>.Continuation
    ) {
        silenceTask?.cancel()
        silenceTask = Task {
            do {
                try await Task.sleep(for: silence)
            } catch {
                return
            }
            await self.finishListen(continuation: continuation, emitFinal: true)
        }
    }

    private func finishListen(
        continuation: AsyncThrowingStream<SpeechTranscript, Error>.Continuation,
        emitFinal: Bool
    ) async {
        guard !finished else { return }
        if emitFinal, !lastText.isEmpty {
            continuation.yield(SpeechTranscript(text: lastText, isFinal: true))
        }
        continuation.finish()
        await stop()
    }

    @available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
    private func startCaptureProvider(
        analyzer: SpeechAnalyzer,
        transcriber: SpeechTranscriber
    ) async throws {
        guard let mic = AVCaptureDevice.default(for: .audio) else {
            throw VoiceError.speechFailed(reason: "No microphone.")
        }
        let provider = try await CaptureInputSequenceProvider.providerWithSession(
            from: mic,
            compatibleWith: [transcriber]
        )
        guard !isStopped else {
            throw CancellationError()
        }
        _ = try await analyzer.analyzeSequence(provider.analyzerInputs)
        try await analyzer.finalizeAndFinishThroughEndOfInput()
    }

    private func startEngine(analyzer: SpeechAnalyzer, format: AVAudioFormat) async throws {
        let engine = AVAudioEngine()
        self.engine = engine
        let inputNode = engine.inputNode
        let nativeFormat = inputNode.outputFormat(forBus: 0)
        guard let converter = AVAudioConverter(from: nativeFormat, to: format) else {
            throw VoiceError.speechFailed(reason: "Unable to convert microphone format.")
        }

        let (inputs, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        inputContinuation = continuation
        try await analyzer.start(inputSequence: inputs)
        guard !isStopped else {
            throw CancellationError()
        }

        inputNode.installTap(onBus: 0, bufferSize: 4096, format: nativeFormat) { buffer, _ in
            let converted = Self.convert(buffer, converter: converter, format: format)
            if let converted {
                continuation.yield(AnalyzerInput(buffer: converted))
            }
        }

        #if os(iOS) || os(visionOS)
        try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .spokenAudio)
        try AVAudioSession.sharedInstance().setActive(true)
        #endif

        try engine.start()
    }

    private static func convert(
        _ buffer: AVAudioPCMBuffer,
        converter: AVAudioConverter,
        format: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        let ratio = format.sampleRate / buffer.format.sampleRate
        let frameCount = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up))
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(frameCount, 1)) else {
            return nil
        }
        var error: NSError?
        var consumed = false
        converter.convert(to: output, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil ? output : nil
    }
}
#endif
