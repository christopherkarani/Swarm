import Foundation
import LettersKit
import Swarm
import SwarmApple

/// Run on the device when the app starts with `--check`. They use the real model, and a calendar that isn't real.
let checks: [DeviceCheck] = [
    DeviceCheck("finds the dates and asks") {
        let changes = try await trial().start(schoolLetter, sample).question?.changes.map(\.summary) ?? []
        return changes.count == 2 && changes.contains { $0.contains("29 January 2027, time 09:00 to 15:30") }
            && changes.contains { $0.contains("15 February 2027 to Friday 19 February 2027") }
    },
    DeviceCheck("carries on after a yes") {
        let world = trial()
        return try await world.approve(world.start(schoolLetter, sample)).output == "Added 2 dates to your calendar."
    },
    DeviceCheck("finds nothing in a letter without dates") {
        try await trial().start(schoolLetter, "Dear parents, thank you for all the cakes. The children loved them.").output == "I found no dates in this letter."
    },
]

private let sample = """
    4 January 2027
    Dear parents, year 4 visits the Science Museum on Friday 29 January, from 9:00 to 15:30. Please bring a packed lunch.
    Half term is from 15 to 19 February.
    """
private func trial() -> World {
    World("check", models: [.standard: OnDevice()], store: MemoryStore())
        .using(NoCalendar(), now: { Date(timeIntervalSince1970: 1_799_107_200) })   // 5 January 2027
}

private struct NoCalendar: DateBook {
    func entries(from start: Date, to end: Date) async throws -> [Entry] { [] }
    func add(_ title: String, _ span: Span, key: String) async throws {}
}
