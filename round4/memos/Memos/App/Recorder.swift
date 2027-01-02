import AVFoundation
import Foundation
import Observation
import Swarm

/// Records one memo at a time. The recording goes on when the screen is locked.
@Observable @MainActor final class Recorder {
    private(set) var startedAt: Date?
    private var recorder: AVAudioRecorder?

    func start() async throws {
        guard startedAt == nil else { return }
        guard await AVAudioApplication.requestRecordPermission() else {
            throw Failure(problem: "This app may not use the microphone", fix: "Allow it in Settings, and try again")
        }
        // A second tap while the permission was asked.
        guard startedAt == nil else { return }
        #if os(iOS)
        try AVAudioSession.sharedInstance().setCategory(.record, mode: .default)
        try AVAudioSession.sharedInstance().setActive(true)
        #endif
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        // Enough for speech: an hour is about 15 MB.
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000]
        let new = try AVAudioRecorder(url: file, settings: settings)
        guard new.record() else { throw Failure(problem: "The microphone can't be used now") }
        recorder = new
        startedAt = Date()
    }

    /// Ends the recording. Returns its file and when it began, or nil when nothing was being recorded.
    func stop() -> (file: URL, startedAt: Date)? {
        guard let recorder, let startedAt else { return nil }
        recorder.stop()
        self.recorder = nil
        self.startedAt = nil
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        return (recorder.url, startedAt)
    }

    /// Sent when a phone call or another app takes the microphone.
    static var interruption: Notification.Name {
        #if os(iOS)
        return AVAudioSession.interruptionNotification
        #else
        return Notification.Name("com.example.memos.never")
        #endif
    }
}
