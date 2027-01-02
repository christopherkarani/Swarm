import AVFoundation
import Foundation
import Observation
import Swarm

/// Records one memo at a time, also while the phone is locked.
@Observable @MainActor final class Recorder {
    static let shared = Recorder()
    private(set) var began: Date?
    private var recorder: AVAudioRecorder?

    var isRecording: Bool { began != nil }
    var file: URL? { recorder?.url }

    func start() async throws {
        guard !isRecording else { return }
        guard await AVAudioApplication.requestRecordPermission() else { throw Failure(problem: "Allow the microphone in Settings first") }
        // Two quick taps both wait for the permission.
        guard !isRecording else { return }
        #if os(iOS)
        try AVAudioSession.sharedInstance().setCategory(.record)
        try AVAudioSession.sharedInstance().setActive(true)
        #endif
        let now = Date()
        // A file of this kind can still be read when it was cut off.
        let new = try AVAudioRecorder(url: library.newRecording(at: now), settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24000, AVNumberOfChannelsKey: 1,
        ])
        guard new.record() else { throw Failure(problem: "The microphone can't be used now") }
        recorder = new
        began = now
    }

    /// Gives the finished recording and when it began.
    func stop() -> (file: URL, began: Date)? {
        guard let recorder, let began else { return nil }
        recorder.stop()
        self.recorder = nil
        self.began = nil
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        return (recorder.url, began)
    }
}
