import SchoolLetter
import Swarm
import SwarmTesting
import Testing

@Test func addsEveryDateAndTellsSamAboutAClash() async throws {
    let log = ToolLog()
    let trip = SchoolDate(title: "Trip", day: "2027-01-31")
    let model = Scripted([.answer(Letter(dates: [trip], summary: "A trip"))])
    let world = World("test", models: [.standard: model], mayReach: .internet)
        .faking(findClash, log, returning: "Dentist").faking(addEvent, log).faking(textSam, log)

    let run = try await world.startAnswering(.yes, schoolLetter, "Dear all")
    #expect(run.output == 1)
    #expect(await log.inputs(of: addEvent) == [trip])
    #expect(await log.inputs(of: textSam) == ["Trip is on the same day as Dentist"])
}
