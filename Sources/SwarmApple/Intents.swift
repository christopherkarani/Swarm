#if canImport(AppIntents) && canImport(SwiftUI)
import AppIntents
import Foundation
import Swarm
import SwiftUI
import UniformTypeIdentifiers
// Xcode adds this by itself. The toolchain from swift.org doesn't.
import _AppIntents_SwiftUI

extension LongRunningIntent where Self: CancellableIntent {
    /// Runs an agent from Shortcuts, Siri, Spotlight or the Action button.
    ///
    /// Before a change, Apple's confirmation card lists what the agent wants to do. Progress shows on the system's own
    /// display, with a stop button. If the system or the person stops it, or the app is closed by force, the run is
    /// saved. Starting the same thing again carries it on, and no change is made twice.
    ///
    /// `swift run agents intents` writes the intents that call this.
    public func runAgent<Input: Generable, Output: Generable>(
        _ agent: Agent<Input, Output>, _ input: Input, in world: World, for person: Person = .owner
    ) async throws -> Output {
        if SiriTest.isOn { return try Output.shape.blank.decoded() }
        return try await work(in: world, person, { try await $0.open(agent, input, for: person) })
    }

    /// Runs an agent that takes nothing.
    public func runAgent<Output: Generable>(_ agent: Agent<Nothing, Output>, in world: World, for person: Person = .owner) async throws -> Output {
        try await runAgent(agent, Nothing(), in: world, for: person)
    }

    private func work<Output: Generable>(in world: World, _ person: Person, _ open: @escaping @Sendable (World) async throws -> String) async throws -> Output {
        let signal = StopSignal(), progress = self.progress
        let watched = world.stopping(on: signal).watching { run, _ in
            let now = RunProgress(run)
            // One step more than is done, as an agent decides as it goes.
            progress.totalUnitCount = Int64(now.done + 2)
            progress.completedUnitCount = Int64(now.done + 1)
            progress.localizedAdditionalDescription = now.doing ?? "Thinking"
        }
        let id = try await open(watched)
        while true {
            let run: Run<Output> = try await performBackgroundTask {
                try await Run(watched.driveWhenFree(id))
            } onCancel: { _ in
                signal.stop("It was stopped from outside the app", within: 3)
            }
            if let output = run.output { return output }
            if run.failure?.saidNo == true { throw IntentProblem("OK, I won't do that.") }
            if let failure = run.failure { throw IntentProblem(failure.problem) }
            guard let question = run.question else { throw IntentProblem("This was paused, and everything is saved. Start it again to go on.") }
            guard question.person == person else { throw IntentProblem("\(question.person) has to agree first. Everything is saved.") }
            _ = try await watched.answer(question.id, try await ask(question), by: person)
        }
    }

    /// Nothing is answered when the card is closed by the system. The question then waits in the app.
    private func ask(_ question: Question) async throws -> Answer {
        let isLost = question.kind == .didItHappen
        let yes = IntentChoiceOption(title: isLost ? "Yes, it did" : "Do it"), no = IntentChoiceOption(title: isLost ? "No, it didn't" : "Don't")
        let chosen = try await requestChoice(
            between: [yes, no], dialog: isLost ? "This was cut off. Did it happen?" : "Is this OK?", view: QuestionCard(question)
        )
        return chosen == yes ? .yes : .no
    }
}

/// What Shortcuts shows when an agent can't finish.
public struct IntentProblem: Error, CustomLocalizedStringResourceConvertible, Sendable {
    let text: String
    public init(_ text: String) { self.text = text }
    public var localizedStringResource: LocalizedStringResource { "\(text)" }
}

/// A result as a person reads it.
public func words(for output: some Generable) -> String { (try? Value(encoding: output)).map(Call.words) ?? "" }

extension Swarm.Image {
    /// A picture that was given to a Shortcut.
    public init(_ file: IntentFile) { self.init(file.data, type: file.type?.preferredMIMEType ?? "image/jpeg") }
}
#endif
