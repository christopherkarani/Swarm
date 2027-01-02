import AVFoundation
import Foundation
import MemosKit
import Swarm
import SwarmApple

/// Run on the device when the app starts with `--check`. They use the real model and speech recognition. Only the last
/// one touches Reminders: it asks for access, and removes what it added.
let checks: [DeviceCheck] = [
    DeviceCheck("finds both tasks and their days") {
        let run = try await trial("I need to buy milk tomorrow. And on Monday I have to call the dentist at half past nine.")
        guard let tasks = tasks(run) else { return false }
        return tasks.count == 2 && tasks.map(\.day) == ["2027-01-03", "2027-01-04"] && tasks[1].time == "09:30"
    },
    DeviceCheck("finds no task where there is none") {
        try await trial("The sea was so quiet this morning. I had forgotten how much I like it here.").output?.outcome == .noTasks
    },
    DeviceCheck("reads a long memo with an older phone's model") {
        let chat = Array(repeating: "Then we walked along the river and talked about the old house for a while.", count: 300)
        let said = ["I have to send Kim the keys."] + chat + ["And I must pay the plumber."]
        return tasks(try await trial(said.joined(separator: " "), OnDevice(holding: 4096)))?.count == 2
    },
    DeviceCheck("writes down a recording") {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("check.caf")
        try await speak("Please remember to buy some milk", into: file)
        return try await words(in: file).lowercased().contains("milk")
    },
    DeviceCheck("Reminders keeps a memo's mark") {
        let list = RemindersList(), memo = "check\(UUID().uuidString.prefix(8))"
        try await list.add([NewTask(title: "Swarm check", day: "2027-01-31", time: nil, note: nil)], of: memo)
        // As after a restart.
        let found = try await RemindersList().tasks(of: memo)
        try await list.remove(memo)
        return found?.map(\.day) == ["2027-01-31"]
    },
]

/// A Saturday, with these words as what was said.
private func trial(_ said: String, _ model: OnDevice = OnDevice()) async throws -> Run<MemoResult> {
    try await World("check", models: [.standard: model])
        .providing(writeDown) { _ in said }
        .providing(findTasks) { _ in nil }
        .providing(addTasks) { _ in Nothing() }
        .start(memoTasks, Memo(id: "check", day: "2027-01-02"))
}

private func tasks(_ run: Run<MemoResult>) -> [NewTask]? {
    (try? run.question?.changes.first?.input.decoded(as: TasksOfMemo.self))?.tasks
}

/// Lets the device say something into a file.
private func speak(_ text: String, into url: URL) async throws {
    let synthesizer = AVSpeechSynthesizer(), writer = Writer(url)
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        synthesizer.write(AVSpeechUtterance(string: text)) { @Sendable buffer in
            if writer.take(buffer) { done.resume() }
        }
    }
}

/// Unchecked because AVAudioFile isn't Sendable. The synthesizer gives one piece after another.
private final class Writer: @unchecked Sendable {
    private let url: URL
    private var file: AVAudioFile?
    private var isDone = false
    init(_ url: URL) { self.url = url }

    /// Returns true once, after the last piece.
    func take(_ buffer: AVAudioBuffer) -> Bool {
        guard !isDone else { return false }
        guard let sound = buffer as? AVAudioPCMBuffer, sound.frameLength > 0 else {
            isDone = true
            file = nil
            return true
        }
        if file == nil { file = try? AVAudioFile(forWriting: url, settings: sound.format.settings, commonFormat: sound.format.commonFormat, interleaved: sound.format.isInterleaved) }
        try? file?.write(from: sound)
        return false
    }
}
