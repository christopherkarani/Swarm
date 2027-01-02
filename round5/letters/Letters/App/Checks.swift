import ImageIO
import LettersKit
import Swarm
import SwarmApple
import SwiftUI
import UniformTypeIdentifiers

/// Run on the device when the app starts with `--check`. They use the real model, and a calendar that isn't real.
let checks: [DeviceCheck] = [
    DeviceCheck("asks before it adds a date, on the right day and time") {
        let events = try await proposed(in: sample)
        return events.contains { $0.day == "Friday 5 February 2027" && $0.starts == "09:15" && $0.title.localizedCaseInsensitiveContains("museum") }
    },
    DeviceCheck("carries on after a yes") {
        let world = trial()
        let run = try await world.start(schoolLetter, sample)
        return try await world.approve(run).output?.hasPrefix("Added") == true
    },
    DeviceCheck("offers every date of a long letter") {
        let talk = String(repeating: "We are proud of what the children have learned this term. ", count: 400)
        let events = try await proposed(in: sample + "\n" + talk + "\nThe spring disco is on 8 March at 6pm.\n" + talk)
        return Set(events.map(\.day)) == ["Friday 5 February 2027", "Monday 8 March 2027"]
    },
    DeviceCheck("finds nothing in a letter without dates") {
        try await trial().start(schoolLetter, "Dear parents, thank you for a lovely term.").output == "I found no dates in this letter. Nothing was added."
    },
    DeviceCheck("reads the words in a photo") {
        guard let photo = await photoOfWords("Museum trip on Friday 5 February at 9.15am") else { return false }
        return await LetterPhoto.words(in: photo).contains("5 February")
    },
]

private let sample = "Dear parents, year 4 visits the museum on Friday 5 February at 9.15am. Please bring lunch."

private func proposed(in letter: String) async throws -> [SchoolEvent] {
    try await trial().start(schoolLetter, letter).question?.changes.map { try $0.input.decoded(as: SchoolEvent.self) } ?? []
}

@MainActor private func photoOfWords(_ words: String) -> Data? {
    let page = ImageRenderer(content: Text(words).font(.system(size: 40)).padding(40).foregroundStyle(.black).background(.white))
    let data = NSMutableData()
    guard let picture = page.cgImage, let file = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(file, picture, nil)
    return CGImageDestinationFinalize(file) ? data as Data : nil
}

/// The model holds as little as on an older phone.
private func trial() -> World {
    World("check", models: [.standard: OnDevice(holding: 4096)], mayReach: .nowhere, store: MemoryStore())
        .providing(lookAtClock) { Today(day: Day(year: 2027, month: 1, day: 2), dayFirst: true) }
        .providing(whatsOn) { _ in [] }
        .providing(addEvent) { _ in Nothing() }
}
