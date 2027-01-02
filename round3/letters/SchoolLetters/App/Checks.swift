import Foundation
import SchoolLettersKit
import Swarm
import SwarmApple

/// Run on the device when the app starts with `--check`. They use the real model, and a calendar that isn't real.
let checks: [DeviceCheck] = [
    DeviceCheck("asks before it adds a date, with the right day and time") {
        let run = try await trial(Pretended()).start(schoolLetter, sample)
        return run.question?.changes.contains { $0.summary.contains("Friday 12 March 2027") && $0.summary.contains("09:15") } == true
    },
    DeviceCheck("carries on after a yes, and adds nothing the second time") {
        let calendar = Pretended()
        for _ in 1 ... 2 {
            let world = trial(calendar)
            var run = try await world.start(schoolLetter, sample)
            if run.status == .waiting { run = try await world.approve(run) }
            guard run.status == .done else { return false }
        }
        return await calendar.saved.count == 1
    },
    DeviceCheck("reads a long letter with 4096 tokens") {
        let filler = String(repeating: "We thank everyone who helped in the library and the garden this term. ", count: 250)
        let long = Letter(text: "\(filler)\n\(sample.text ?? "")\n\(filler)", photo: nil)
        return try await trial(Pretended()).start(schoolLetter, long).question?.changes.contains { $0.summary.contains("Friday 12 March 2027") } == true
    },
]

private let sample = Letter(text: "Dear parents, year 4 visits the museum on Friday 12 March at 9.15am.", photo: nil)

private actor Pretended: DayBook {
    private(set) var saved: [Entry] = []
    func entries(on day: Day) -> [Entry] { saved.filter { $0.day == day } }
    func has(_ key: String, on day: Day) -> Bool { false }
    func add(_ entry: Entry, key: String, unless isThere: @Sendable ([Entry]) -> Bool) { if !isThere(entries(on: entry.day)) { saved.append(entry) } }
}

private func trial(_ calendar: Pretended) -> World {
    .letters(
        "check", model: OnDevice(holding: 4096), store: MemoryStore(), calendar: calendar,
        phone: { Phone(year: 2027, month: 1, day: 2, monthFirst: false) }, reading: { _ in "" }
    )
}
