import Foundation

/// The part that touches the world: it asks `next` what to do, does it, and saves what happened.
extension Event {
    init(_ run: SavedRun, _ fact: Fact, at step: String = "", line: Int = 0, madeFrom: [Int] = [], offset: Int = 0, time: Date = Date()) {
        self.init(id: run.events.count + offset, step: step, line: line, at: time, madeFrom: madeFrom, fact: fact)
    }
}

extension World {
    func event(_ run: SavedRun, _ fact: Event.Fact, at step: String = "", line: Int = 0, madeFrom: [Int] = [], offset: Int = 0) -> Event {
        Event(run, fact, at: step, line: line, madeFrom: madeFrom, offset: offset, time: now())
    }

    /// Takes the run, works on it, and lets it go.
    func claiming(_ id: String, patience: Double = 0.75, _ body: (inout SavedRun, Lease) async throws -> Void) async throws {
        var lease: Lease?
        // Someone who is just saving an answer or a pause will be done in a moment.
        var wait = 0.05, waited = 0.0
        while true {
            lease = try await store.claim(id, for: leaseSeconds)
            if lease != nil || waited >= patience { break }
            try await Task.sleep(for: .seconds(wait))
            waited += wait
            wait = min(wait * 2, 0.4)
        }
        guard let lease else { throw StoreError.busy(id) }
        do {
            guard var saved = try await store.load(id) else { throw StoreError.notFound(id) }
            guard saved.format <= 1 else { throw StoreError.damaged("run \(id) was saved by a newer Swarm") }
            try await body(&saved, lease)
        } catch {
            // Letting go must work even when this task was cancelled.
            await Task { try? await store.release(lease) }.value
            throw error
        }
        await Task { try? await store.release(lease) }.value
    }

    func add(_ events: [Event], to run: inout SavedRun, _ lease: Lease) async throws {
        let updated = SavedRun(run, adding: events)
        try await store.append(events, to: updated, holding: lease)
        run = updated
        watching?(updated, events)
    }

    /// Runs until the agent is done, needs a person or has to stop.
    public func drive(_ id: String) async throws -> SavedRun {
        var result: SavedRun?
        try await claiming(id) { run, lease in
            result = run
            guard run.status != .done, run.status != .failed else { return }
            let missing = check(run.agent)
            if !missing.isEmpty { throw Problems(missing) }

            let renewing = Task { [store, leaseSeconds] in
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(leaseSeconds / 3))
                    try await store.renew(lease, for: leaseSeconds)
                }
            }
            defer { renewing.cancel() }
            try await go(&run, lease)
            result = run
        }
        cuts.forget(id)
        // A chat does this once its answer was seen.
        if let result, result.chat == nil, result.events.contains(where: { if case .returned(_, let call, _) = $0.fact { call.memory?.kind == .forget } else { false } }) { try await tidy(result.person) }
        return result!
    }

    private func go(_ run: inout SavedRun, _ lease: Lease) async throws {
        while true {
            if let reason = stopSignal.reason { return try await add([event(run, .stopped(reason, retryAt: nil))], to: &run, lease) }
            if Task.isCancelled { return try await stopAfterCancel(&run, lease) }
            switch next(run, rules) {
            case .finish(let value, let madeFrom, let limit, let outside):
                if let problem = run.agent.gives.mismatch(value) {
                    let failure = Failure(problem: "\(run.agent.name) returned the wrong thing: \(problem)")
                    try await tell(run, .failed(failure, run: run.id))
                    return try await add([event(run, .ended(failure))], to: &run, lease)
                }
                if run.chat == nil { try await telling?(News(kind: .done(value), run: run)) }
                try await tell(run, .agent(value.text, run: run.id), limit, outside)
                return try await add([event(run, .finished(value), madeFrom: madeFrom)], to: &run, lease)
            case .fail(let failure):
                try await tell(run, .failed(failure, run: run.id))
                return try await add([event(run, .ended(failure), line: failure.line)], to: &run, lease)
            case .wait(let question):
                if run.question == question { return }
                if question.kind == .approve {
                    let wrong = await question.changes.asyncCompactMap { call in await self.problem(with: call, run).map { (call, $0) } }
                    if !wrong.isEmpty {
                        let events = wrong.enumerated().map { event(run, .failed($0.element.1, call: $0.element.0.fingerprint), at: $0.element.0.step, line: $0.element.0.line, madeFrom: $0.element.0.madeFrom, offset: $0.offset) }
                        try await add(events, to: &run, lease)
                        continue
                    }
                }
                try await tell(run, .asked(question))
                return try await add([event(run, .waiting(question), line: question.changes.first?.line ?? 0)], to: &run, lease)
            case .sleep(let pause, let step, let line):
                let until = switch pause {
                case .until(let date): date
                case .seconds(let seconds): now().addingTimeInterval(Double(seconds))
                }
                if until <= now() {
                    try await add([event(run, .woke, at: step, line: line)], to: &run, lease)
                    continue
                }
                if case .sleeping(until)? = run.events.last?.fact { return }
                try await tell(run, .later(until, run: run.id))
                return try await add([event(run, .sleeping(until: until), at: step, line: line)], to: &run, lease)
            case .perform(let work):
                if let stop = try await perform(Array(work.prefix(atOnce)), &run, lease) {
                    if Task.isCancelled { return try await stopAfterCancel(&run, lease) }
                    try await tellIfStuck(run, stop)
                    return try await add([event(run, stop)], to: &run, lease)
                }
            }
        }
    }

    /// A short pause is nobody's concern, and the same long one is told once.
    private func tellIfStuck(_ run: SavedRun, _ stop: Event.Fact) async throws {
        guard run.chat == nil, stopSignal.reason == nil, case .stopped(let why, let retryAt) = stop, why != "Cancelled" else { return }
        if let retryAt, retryAt.timeIntervalSince(now()) < 600 { return }
        if case .stopped(why, _)? = run.events.last?.fact { return }
        try await telling?(News(kind: .paused(why, until: retryAt), run: run))
    }

    /// Saving the pause has to work inside a cancelled task, so it gets a task of its own.
    private func stopAfterCancel(_ run: inout SavedRun, _ lease: Lease) async throws {
        let before = run
        run = try await Task {
            var copy = before
            try await add([event(copy, .stopped("Cancelled", retryAt: nil))], to: &copy, lease)
            return copy
        }.value
    }

    private enum Done: Sendable {
        case saved(Work, Event.Fact, limit: Reach? = nil)
        /// Nothing to save. The run stops, or looks again.
        case stop(Event.Fact?)
        case late
    }

    /// Does the work together. Returns why the run has to stop, or nil to go on.
    private func perform(_ work: [Work], _ run: inout SavedRun, _ lease: Lease) async throws -> Event.Fact? {
        if case .change(let call)? = work.first {
            try await add([event(run, .began(call), at: call.step, line: call.line, madeFrom: call.madeFrom)], to: &run, lease)
        }
        let (results, send) = AsyncStream.makeStream(of: Done.self)
        let current = run
        let tasks = work.map { item in
            Task { send.yield(await attempt(item, current)) }
        }
        let watcher = Task { [stopSignal] in
            await stopSignal.deadline()
            if !Task.isCancelled { send.yield(.late) }
        }
        defer {
            watcher.cancel()
            for task in tasks { task.cancel() }
        }
        return try await withTaskCancellationHandler {
            var left = work.count
            var stop: Event.Fact?
            for await done in results {
                switch done {
                case .saved(let item, let fact, let limit):
                    var saved = event(run, fact, at: item.step, line: item.line, madeFrom: item.madeFrom)
                    saved.limit = limit
                    try await add([saved], to: &run, lease)
                    if case .replied(let reply, _) = fact, case .reply(_, let role, _, _, _) = item { try await spend(reply, role) }
                case .stop(let why): stop = stop ?? why
                case .late: return .stopped(stopSignal.reason ?? "Cancelled", retryAt: nil)
                }
                left -= 1
                if left == 0 { break }
            }
            return stop
        } onCancel: {
            send.yield(.late)
        }
    }

    private func context(_ call: Call, _ run: SavedRun) -> Context {
        // A chat that was deleted and begun again counts its answers from 1 again.
        let start = run.chat == nil ? "" : ".\(Int(run.startedAt.timeIntervalSince1970))"
        return Context(person: run.person, run: run.id, key: "\(run.id)\(start).\(call.fingerprint)")
    }

    /// Why this change can't be right, for `requiring`.
    private func problem(with call: Call, _ run: SavedRun) async -> String? {
        guard let check = required[call.tool] else { return nil }
        do {
            try await check(call.input, context(call, run))
            return nil
        } catch { return "\(error)" }
    }

    private func attempt(_ work: Work, _ run: SavedRun) async -> Done {
        switch work {
        case .reply(let request, let role, _, _, _): return await reply(work, request, role, run)
        case .read(let call), .change(let call), .settle(let call):
            if call.does == .calculates {
                guard let code = Functions.find(call) else {
                    return .stop(.stopped("This process doesn't have the function \(call.tool). Give its agent to Worker(…, agents:), or use the agent here first", retryAt: nil))
                }
                do {
                    return .saved(work, .returned(try code(call.input), call: call, change: false))
                } catch {
                    return .saved(work, .failed("\(error)", call: call.fingerprint))
                }
            }
            if let memory = call.memory {
                do {
                    let (value, limit) = try await use(memory, call, run)
                    return .saved(work, .returned(value, call: call, change: memory.kind != .recall), limit: limit)
                } catch {
                    return .saved(work, .failed("\(error)", call: call.fingerprint))
                }
            }
            guard let tool = provided[call.tool] else { return .stop(.stopped("\(name) doesn't provide \(call.tool)", retryAt: nil)) }
            let context = context(call, run)
            if case .change = work, let why = await problem(with: call, run) { return .saved(work, .failed(why, call: call.fingerprint)) }
            do {
                if case .settle = work {
                    guard let settle = tool.settle else { return .stop(nil) }
                    guard let value = try await settle(call.input, context) else { return .saved(work, .didNotHappen(call: call.fingerprint)) }
                    return .saved(work, .returned(value, call: call, change: true))
                }
                let value = try await tool.run(call.input, context)
                let isChange = if case .change = work { true } else { false }
                return .saved(work, .returned(value, call: call, change: isChange))
            } catch is CancellationError {
                return .stop(.stopped("Cancelled", retryAt: nil))
            } catch is OutcomeUnknown {
                if case .settle = work { return .stop(.stopped("Couldn't find out yet whether \(call.tool) happened", retryAt: now().addingTimeInterval(60))) }
                // `began` is saved and nothing else is, so `next` finds out or asks.
                if case .change = work { return .stop(nil) }
                return .saved(work, .failed("The outcome isn't known", call: call.fingerprint))
            } catch {
                if case .settle = work {
                    return .stop(.stopped("Couldn't find out whether \(call.tool) happened: \(error)", retryAt: Date(timeIntervalSinceNow: 60)))
                }
                return .saved(work, .failed("\(error)", call: call.fingerprint))
            }
        }
    }

    private func reply(_ work: Work, _ original: ModelRequest, _ role: Role, _ run: SavedRun) async -> Done {
        guard let model = models[role] else { return .stop(.stopped("\(name) has no model for .\(role.rawValue)", retryAt: nil)) }
        do {
            if let later = try await overBudget() { return .stop(.stopped("This month's budget is used up", retryAt: later)) }
        } catch {
            return .stop(.stopped("Can't read what was spent: \(error)", retryAt: now().addingTimeInterval(60)))
        }
        let fingerprint = Fingerprint(of: original)
        var request = original
        var busy = 0
        /// Saves how much too long this is, so that `next` makes it smaller.
        func tooLong(_ by: Int?) -> Done { .saved(work, .tooLong(by: by ?? Fit.tokens(original) / 5, request: fingerprint)) }
        if let holds = model.holds, let size = try? await model.tokens(in: original) {
            let most = holds - Fit.room(holds)
            if size > most { return tooLong(size - most) }
        }
        while true {
            do {
                let reply: ModelReply
                if request.conversation != nil {
                    previewing?(run, "")
                    reply = try await cuts.reply(run.id, request, model) { previewing?(run, $0) }
                } else {
                    reply = try await model.reply(to: request)
                }
                guard case .answer(let value) = reply.content, let problem = request.wants.mismatch(value) else {
                    if case .calls = reply.content, request.tools.isEmpty { return .saved(work, .failed("The model used a tool, and there are none", call: fingerprint)) }
                    return .saved(work, .replied(reply, request: fingerprint))
                }
                guard request.correction == nil else { return .saved(work, .failed("The model's reply doesn't fit \(request.wants.name): \(problem)", call: fingerprint)) }
                request.correction = problem
            } catch ModelError.unavailable(let why, let after) {
                busy += 1
                let wait = after ?? pow(2, Double(busy))
                guard busy < 4, wait <= 20 else {
                    return .stop(.stopped("The model is unavailable: \(why)", retryAt: Date(timeIntervalSinceNow: max(wait, 60))))
                }
                do { try await Task.sleep(for: .seconds(wait * Double.random(in: 0.7 ... 1.3))) } catch { return .stop(.stopped("Cancelled", retryAt: nil)) }
            } catch ModelError.tooLong(let by) {
                return tooLong(by)
            } catch is CancellationError {
                return .stop(.stopped("Cancelled", retryAt: nil))
            } catch ModelError.misconfigured(let why) {
                return .stop(.stopped("The model connection is set up wrongly: \(why)", retryAt: Date(timeIntervalSinceNow: 3600)))
            } catch {
                return .saved(work, .failed("\(error)", call: fingerprint))
            }
        }
    }
}

extension Sequence where Element: Sendable {
    fileprivate func asyncCompactMap<New>(_ body: (Element) async -> New?) async -> [New] {
        var found: [New] = []
        for item in self { if let new = await body(item) { found.append(new) } }
        return found
    }
}

extension Work {
    var step: String {
        switch self {
        case .reply(_, _, let step, _, _): step
        case .read(let call), .change(let call), .settle(let call): call.step
        }
    }

    var line: Int {
        switch self {
        case .reply(_, _, _, let line, _): line
        case .read(let call), .change(let call), .settle(let call): call.line
        }
    }

    var madeFrom: [Int] {
        switch self {
        case .reply(_, _, _, _, let madeFrom): madeFrom
        case .read(let call), .change(let call), .settle(let call): call.madeFrom
        }
    }
}
