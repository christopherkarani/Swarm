#if canImport(FoundationModels)
import Foundation
import FoundationModels
import Swarm
@testable import SwarmApple
import SwarmTesting
import Testing

@Swarm.Generable struct Trip { var title: String; var days: Int; var kind: Kind; var place: Place?; var stops: [Place] }
@Swarm.Generable struct Place { var name: String }
@Swarm.Generable enum Kind: String { case school, family }

private let findPlace = Swarm.Tool<String, String>("opening_hours", "The opening hours of a museum, by its name.", does: .reads, sends: .nowhere)

@Suite struct FormTests {
    @Test func everyShapeMakesASchema() throws {
        var forms = Forms()
        let root = DynamicGenerationSchema(name: "Reply", properties: [forms.property("answer", "", [Trip].shape)])
        _ = try GenerationSchema(root: root, dependencies: forms.dependencies)
        #expect(forms.dependencies.count == 3)
    }

    @Test func wholeNumbersComeBackWhole() {
        let value: Value = ["title": "a", "days": 3.0, "kind": "school", "stops": []]
        let fitted = value.fitted(to: Trip.shape)
        guard case .int(3)? = fitted["days"] else { Issue.record("days is \(String(describing: fitted["days"]))"); return }
        #expect(Trip.shape.mismatch(fitted) == nil)
    }
}

/// Uses the real model, so answers can vary. Only run where it is available, with SWARM_TEST_APPLE=1.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SWARM_TEST_APPLE"] != nil && OnDevice().problem == nil))
struct OnDeviceTests {
    @Test(.timeLimit(.minutes(1))) func answersInText() async throws {
        let agent = #Agent("hello") { (name: String) in try await ask("Write a one-line greeting to this person.", about: name) }
        let run = try await World("mac", models: [.standard: OnDevice()]).start(agent, "Ada")
        #expect(run.failure == nil)
        #expect(run.output?.contains("Ada") == true)
    }

    @Test(.timeLimit(.minutes(1))) func answersInAType() async throws {
        let agent = #Agent("trip") { (text: String) in try await ask("Read this note about a trip.", about: text, as: Trip.self) }
        let run = try await World("mac", models: [.standard: OnDevice()]).start(agent, "School trip to the Science Museum in London, 3 days. We stop in Oxford on the way.")
        #expect(run.failure == nil)
        #expect(run.output?.days == 3)
        #expect(run.output?.kind == .school)
    }

    @Test(.timeLimit(.minutes(2))) func usesAToolToReachAGoal() async throws {
        let agent = #Agent("hours") { (question: String) in
            try await pursue("Answer the question. Look the hours up, and don't guess them.", about: question, with: [findPlace], atMost: 4)
        }
        let log = ToolLog()
        let world = World("mac", models: [.standard: OnDevice()]).faking(findPlace, log, returning: "10:15 to 17:45")
        let run = try await world.start(agent, "When does the Science Museum open?")
        #expect(run.failure == nil)
        #expect(await log.inputs(of: findPlace).isEmpty == false)
        #expect(run.output?.contains("10:15") == true)
    }
}
#endif
