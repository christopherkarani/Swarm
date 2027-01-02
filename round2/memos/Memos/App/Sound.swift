import AVFoundation
import Foundation
import MemosKit
import Observation
import Speech
import Swarm

/// Writes down what is said in a sound file. Apple's recognition runs on the device, and only its language is downloaded.
func words(in sound: URL) async throws -> String {
    var found: Locale?
    for locale in [Locale.current] + Locale.preferredLanguages.map(Locale.init(identifier:)) where found == nil {
        found = await SpeechTranscriber.supportedLocale(equivalentTo: locale)
    }
    guard let locale = found else { throw Failure(problem: "Speech recognition on this device doesn't know your language") }
    let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
    if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) { try await request.downloadAndInstall() }

    let file = try AVAudioFile(forReading: sound)
    let analyzer = SpeechAnalyzer(modules: [transcriber])
    let reading = Task {
        var text = ""
        for try await result in transcriber.results { text += String(result.text.characters) }
        return text
    }
    do {
        if let end = try await analyzer.analyzeSequence(from: file) {
            try await analyzer.finalizeAndFinish(through: end)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        return try await reading.value
    } catch {
        reading.cancel()
        await analyzer.cancelAndFinishNow()
        throw error
    }
}

/// Takes a recording from anywhere into the library, with the day on which it was made.
func bringIn(_ sound: URL, name: String? = nil) async throws -> SavedMemo {
    let isOurs = sound.startAccessingSecurityScopedResource()
    defer { if isOurs { sound.stopAccessingSecurityScopedResource() } }
    var recorded = try? await AVURLAsset(url: sound).load(.creationDate)?.load(.dateValue)
    if recorded == nil { recorded = try? sound.resourceValues(forKeys: [.creationDateKey]).creationDate }
    return try await library.add(sound, name: name, recorded: recorded.map { min($0, Date()) })
}

/// The microphone. The button and the Action button's Shortcut share it.
@Observable @MainActor final class Recorder {
    static let shared = Recorder()
    private(set) var since: Date?
    private(set) var problem: String?
    @ObservationIgnored private var recorder: AVAudioRecorder?

    func start() async {
        guard since == nil else { return }
        problem = nil
        guard await AVAudioApplication.requestRecordPermission() else { problem = "Allow the microphone for this app in Settings first"; return }
        // Someone may have tapped twice while that was asked.
        guard since == nil else { return }
        do {
            #if os(iOS)
            try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP])
            try AVAudioSession.sharedInstance().setActive(true)
            #endif
            let now = Date()
            let name = now.formatted(.iso8601.timeSeparator(.omitted))
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).m4a")
            let recorder = try AVAudioRecorder(url: file, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24000, AVNumberOfChannelsKey: 1, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
            ])
            guard recorder.record() else { throw Failure(problem: "The microphone is in use") }
            self.recorder = recorder
            since = now
        } catch let failure as Failure {
            problem = failure.problem
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Ends the recording and returns its file.
    func stop() -> URL? {
        guard let recorder else { return nil }
        recorder.stop()
        self.recorder = nil
        since = nil
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        return recorder.url
    }
}
