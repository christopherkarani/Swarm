#if canImport(FoundationModels)
import CoreGraphics
import Foundation
import FoundationModels
import ImageIO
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

@Suite struct DeadlineTests {
    @Test(.timeLimit(.minutes(1))) func stopsWaitingForAModelThatNeverAnswers() async throws {
        await #expect(throws: ModelError.self) {
            // This ignores being cancelled, as Apple's model did.
            try await withDeadline(0.05) { await withUnsafeContinuation { (_: UnsafeContinuation<Int, Never>) in } }
        }
        #expect(try await withDeadline(5) { 3 } == 3)
    }

    @Test(.timeLimit(.minutes(1))) func stopsWhenTheTaskIsCancelled() async {
        let task = Task { try await withDeadline(60) { await withUnsafeContinuation { (_: UnsafeContinuation<Int, Never>) in } } }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

private func picture(red: CGFloat, blue: CGFloat) throws -> Swarm.Image {
    let context = try #require(CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: red, green: 0, blue: blue, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
    let data = NSMutableData()
    let file = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(file, try #require(context.makeImage()), nil)
    CGImageDestinationFinalize(file)
    return Swarm.Image(data as Data, type: "image/png")
}

@Swarm.Generable enum Colour: String { case red, green, blue }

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

    @Test(.timeLimit(.minutes(1))) func looksAtPictures() async throws {
        let agent = #Agent("colour") { (picture: Swarm.Image) in try await ask("What colour fills this picture?", about: picture, as: Colour.self) }
        let world = World("mac", models: [.standard: OnDevice()])
        #expect(try await world.start(agent, picture(red: 1, blue: 0)).output == .red)
        #expect(try await world.start(agent, picture(red: 0, blue: 1)).output == .blue)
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
