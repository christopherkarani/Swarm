#if canImport(SwiftUI) && canImport(Observation)
import Foundation
import Observation
import Swarm
import SwiftUI

/// One agent on one screen: starts it, shows how far it is, asks, and carries on after the app was closed.
///
/// ```swift
/// @State private var letter = LiveRun(schoolLetter, in: world)
///
/// var body: some View {
///     VStack {
///         Button("Read it") { letter.start(text) }
///         RunStatus(letter) { count in Text("Added \(count) dates") }
///     }
///     .task { letter.carryOn() }
/// }
/// ```
@Observable @MainActor public final class LiveRun<Input: Generable, Output: Generable> {
    public enum Phase {
        case idle
        /// What it does now, in words.
        case working(String)
        case asking(Question)
        /// Saved. ``carryOn()`` goes on.
        case paused(String)
        case done(Output)
        /// The person said no. Nothing more was done.
        case declined
        case failed(String)
    }

    public private(set) var phase = Phase.idle
    /// Goes up with every finished step.
    public private(set) var steps = 0
    private let agent: Agent<Input, Output>
    private let world: World
    private let person: Person
    private var run: String?
    private var signal = StopSignal()
    private var task: Task<Void, Never>?

    public init(_ agent: Agent<Input, Output>, in world: World, for person: Person = .owner) {
        self.agent = agent
        self.world = world
        self.person = person
    }

    public var isBusy: Bool { if case .working = phase { true } else { false } }

    /// Starts the agent, or goes on with the run that is still open for this input.
    public func start(_ input: Input) {
        guard !isBusy else { return }
        begin { [agent, world, person] in try await world.open(agent, input, for: person) }
    }

    /// Goes on with what was open when the app last closed. Does nothing when nothing was.
    public func carryOn() {
        guard !isBusy else { return }
        if let run { return begin { run } }
        task = Task {
            // A run that was cut off a moment ago is free again after 30 seconds.
            for wait in [0.0, 31] {
                try? await Task.sleep(for: .seconds(wait))
                guard case .idle = phase, !Task.isCancelled else { return }
                guard let open = try? await world.open(of: agent.name, for: person) else { continue }
                if let question = open.question {
                    run = open.id
                    phase = .asking(question)
                } else {
                    begin { open.id }
                }
                return
            }
        }
    }

    /// Answers what it asks, and goes on.
    public func answer(_ answer: Answer) {
        guard case .asking(let question) = phase else { return }
        begin { [world, person] in
            guard try await world.answer(question.id, answer, by: person) != .notAllowed else { throw NotAllowed(person: person, question: question.id) }
            return question.run
        }
    }

    /// Clears the result from the screen.
    public func reset() {
        guard !isBusy else { return }
        phase = .idle
        steps = 0
        run = nil
    }

    /// Saves the run where it is.
    public func stop() { signal.stop("Stopped", within: 3) }

    private func begin(_ open: @escaping @Sendable () async throws -> String) {
        task?.cancel()
        phase = .working("Starting")
        signal = StopSignal()
        let watched = world.stopping(on: signal).watching { [weak self] saved, _ in
            let now = RunProgress(saved)
            Task { @MainActor in self?.show(now) }
        }
        task = Task {
            do {
                let id = try await open()
                run = id
                let result = try await Run<Output>(watched.driveWhenFree(id))
                steps = RunProgress(result.saved).done
                if let output = result.output {
                    phase = .done(output)
                    run = nil
                } else if let question = result.question {
                    phase = .asking(question)
                } else if let failure = result.failure {
                    phase = failure.saidNo ? .declined : .failed(failure.problem)
                    run = nil
                } else if case .stopped(let why, _)? = result.saved.events.last?.fact, why != "Stopped", why != "Cancelled" {
                    phase = .paused("\(why). Everything is saved")
                } else {
                    phase = .paused("Everything is saved")
                }
            } catch is CancellationError {
            } catch {
                phase = .failed("\(error)")
            }
        }
    }

    private func show(_ now: RunProgress) {
        guard isBusy else { return }
        steps = now.done
        phase = .working(now.doing ?? "Thinking")
    }
}

extension LiveRun.Phase: Equatable where Output: Equatable {}

/// Shows a ``LiveRun``: progress with a stop button, the question card, and the result.
public struct RunStatus<Input: Generable, Output: Generable, Result: View>: View {
    private let run: LiveRun<Input, Output>
    private let result: (Output) -> Result

    public init(_ run: LiveRun<Input, Output>, @ViewBuilder result: @escaping (Output) -> Result) {
        self.run = run
        self.result = result
    }

    public var body: some View {
        switch run.phase {
        case .idle: EmptyView()
        case .working(let what):
            HStack {
                ProgressView()
                Text(what)
                Spacer()
                // In a List, a row's plain buttons are all pressed together.
                Button("Stop", role: .cancel) { run.stop() }.buttonStyle(.borderless)
            }
        case .asking(let question): QuestionCard(question) { run.answer($0) }
        case .paused(let why):
            HStack {
                Text(why)
                Spacer()
                Button("Go on") { run.carryOn() }.buttonStyle(.borderless)
            }
        case .done(let output): result(output)
        case .declined: Label("OK, I won't do that.", systemImage: "hand.raised")
        case .failed(let problem): Label(problem, systemImage: "exclamationmark.triangle")
        }
    }
}

/// Lists exactly what an agent wants to do. With a handler it has the buttons for the answer too.
public struct QuestionCard: View {
    private let question: Question
    private let answer: ((Answer) -> Void)?

    public init(_ question: Question, answer: ((Answer) -> Void)? = nil) {
        self.question = question
        self.answer = answer
    }

    public var body: some View {
        let isLost = question.kind == .didItHappen
        VStack(alignment: .leading, spacing: 12) {
            if answer != nil { Text(isLost ? "This was cut off. Did it happen?" : "Is this OK?").font(.headline) }
            ForEach(Array(question.changes.enumerated()), id: \.offset) { _, change in
                Label {
                    VStack(alignment: .leading) {
                        Text(change.summary)
                        if change.leaves { Text("Leaves this device").font(.caption).foregroundStyle(.secondary) }
                    }
                } icon: {
                    Image(systemName: change.leaves ? "paperplane" : "pencil")
                }
            }
            if let answer {
                HStack {
                    Button(isLost ? "No, it didn't" : "Don't", role: .cancel) { answer(.no) }.buttonStyle(.bordered)
                    Button(isLost ? "Yes, it did" : "Do it") { answer(.yes) }.buttonStyle(.borderedProminent)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }
}
#endif
