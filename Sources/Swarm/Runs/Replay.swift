import Foundation

/// What a changed agent would have done with the same input and the same recorded replies.
public struct Replay: Codable, Sendable, Hashable {
    /// True if the output and every change are the same.
    public let isSame: Bool
    /// The first thing the old run has no record of, so nothing after it is known.
    public let unknown: String?
    public let line: Int?
    public let outputBefore: Value?
    public let outputNow: Value?
    /// Changes the old run made and this one wouldn't.
    public let changesGone: [Made]
    /// Changes this one would make and the old run didn't.
    public let changesNew: [Made]

    public struct Made: Codable, Sendable, Hashable {
        public let tool: String
        public let input: Value
    }
}

extension World {
    /// Runs an agent against a saved run. Nothing outside is touched: every reply and result comes from
    /// the old run, and changes are only compared.
    public func replay(_ old: SavedRun, with agent: some AnyAgent) -> Replay {
        var replies: [Fingerprint: ModelReply] = [:]
        var tooLong: [Fingerprint: Int] = [:]
        var results: [Replay.Made: [Value]] = [:]
        var before: [Replay.Made] = []
        var outputBefore: Value?
        for event in old.events {
            switch event.fact {
            case .replied(let reply, let request): replies[request] = reply
            case .tooLong(let by, let request): tooLong[request] = by
            case .returned(let value, let call, let isChange):
                let made = Replay.Made(tool: call.tool, input: call.input)
                results[made, default: []].append(value)
                if isChange { before.append(made) }
            case .finished(let value): outputBefore = value
            default: break
            }
        }

        var rules = rules
        rules.allowed.formUnion(agent.blueprint.steps.flatMap(\.tools).map(\.0.name))
        rules.askFirst = []
        rules.mayReach = .anywhere
        var run = SavedRun(id: old.id, person: old.person, agent: agent.blueprint, input: old.input, startedAt: old.startedAt, chat: old.chat)
        var now: [Replay.Made] = []
        func report(_ unknown: String?, _ line: Int?, _ output: Value?) -> Replay {
            var gone = before, new = now
            for one in now { if let index = gone.firstIndex(of: one) { gone.remove(at: index) } }
            for one in before { if let index = new.firstIndex(of: one) { new.remove(at: index) } }
            let isSame = unknown == nil && now == before && output == outputBefore
            return Replay(isSame: isSame, unknown: unknown, line: line, outputBefore: outputBefore, outputNow: output, changesGone: unknown == nil ? gone : [], changesNew: new)
        }
        while true {
            switch next(run, rules) {
            case .finish(let value, _, _, _): return report(nil, nil, value)
            case .fail(let failure): return report(old.status == .failed ? nil : "It would fail: \(failure)", failure.line, nil)
            case .wait(let question): return report("It would ask about \(question.changes.map(\.tool).joined(separator: ", "))", question.changes.first?.line, nil)
            case .sleep(_, let step, let line):
                run.events.append(Event(id: run.events.count, step: step, line: line, at: old.startedAt, madeFrom: [], fact: .woke))
            case .perform(let work):
                for item in work {
                    let fact: Event.Fact
                    switch item {
                    case .reply(let request, _, _, let line, _):
                        let fingerprint = Fingerprint(of: request)
                        if let by = tooLong[fingerprint] {
                            run.events.append(Event(id: run.events.count, step: item.step, line: line, at: old.startedAt, madeFrom: [], fact: .tooLong(by: by, request: fingerprint)))
                            continue
                        }
                        guard let reply = replies[fingerprint] else { return report("The old run never asked a model this: \(request.prompt)", line, nil) }
                        fact = .replied(reply, request: fingerprint)
                    case .read(let call), .change(let call), .settle(let call):
                        let made = Replay.Made(tool: call.tool, input: call.input)
                        let isChange = if case .read = item { false } else { true }
                        if isChange { now.append(made) }
                        if call.does == .calculates, let value = try? Functions.find(call)?(call.input) {
                            // The function as it is written now.
                            run.events.append(Event(id: run.events.count, step: item.step, line: item.line, at: old.startedAt, madeFrom: item.madeFrom, fact: .returned(value, call: call, change: false)))
                            continue
                        }
                        // Used in the order they happened. The last one also stands for any more.
                        if var values = results[made] {
                            fact = .returned(values[0], call: call, change: isChange)
                            if values.count > 1 { values.removeFirst(); results[made] = values }
                        } else if isChange, agent.blueprint.steps.flatMap(\.tools).first(where: { $0.0.name == call.tool })?.0.gives == .nothing {
                            fact = .returned(.null, call: call, change: true)
                        } else {
                            return report("The old run has no result for \(call.tool) \(call.input.json)", call.line, nil)
                        }
                    }
                    run.events.append(Event(id: run.events.count, step: item.step, line: item.line, at: old.startedAt, madeFrom: item.madeFrom, fact: fact))
                }
            }
        }
    }
}

extension World {
    /// Where the standard model sends what it is asked. A script stands for that model, also for one on the device.
    package var modelReach: Reach { rules.models[.standard] ?? .internet }

    /// This world with one written model for every role, and `result` in place of all real tools.
    package func scripted(_ model: any Model, store: any RunStore, agent: some AnyAgent, _ result: @escaping @Sendable (Contract) async throws -> Value) -> World {
        var copy = World(name, models: [.small: model, .standard: model, .careful: model], mayReach: rules.mayReach.union(model.reach), store: store)
        for (contract, _) in agent.blueprint.steps.flatMap(\.tools) where contract.does != .calculates {
            copy.provided[contract.name] = Provided(contract: contract, run: { _, _ in
                let value = try await result(contract)
                if let problem = contract.gives.mismatch(value) { throw Failure(problem: "The scripted result for \(contract.name) is wrong: \(problem)") }
                return value
            }, settle: nil)
        }
        return copy
    }

    /// What the model was asked before it gave this reply. Runs keep only a fingerprint of it, so this
    /// works it out again from the events before.
    package func prompt(of event: Event, in run: SavedRun) -> String? {
        guard case .perform(let work) = next(SavedRun.copy(run, events: Array(run.events.prefix(event.id))), rules) else { return nil }
        for case .reply(let request, _, event.step, _, _) in work { return request.prompt }
        return nil
    }
}
