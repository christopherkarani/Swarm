import Foundation

/// How far a run is, for a screen or a Lock Screen activity.
public struct RunProgress: Sendable, Hashable {
    /// Replies and tool uses that are finished. An agent decides as it goes, so there is no total.
    public let done: Int
    /// What the run does now, such as "Adds one calendar event". Nil while the model thinks.
    public let doing: String?

    public init(_ run: SavedRun) {
        done = run.events.count { event in
            switch event.fact {
            case .replied, .returned, .failed, .didNotHappen: true
            default: false
            }
        }
        doing = if case .began(let call)? = run.events.last?.fact { call.about.trimmingSuffix(".") } else { nil }
    }
}

extension Call {
    /// This change in one line, such as "Adds one calendar event: Museum, 2027-01-31".
    public var summary: String {
        let text = fields.map { $0.isEmpty ? $1 : "\($0) \($1)" }.joined(separator: ", ")
        return about.trimmingSuffix(".") + (text.isEmpty ? "" : ": \(text)")
    }

    /// The input as people read it, in the order its fields are written in code. Empty fields are left out. An input that
    /// isn't a struct has one field without a name.
    public var fields: [(name: String, text: String)] {
        guard case .record(let fields) = input, fields["imageType"] == nil else { return input == .null ? [] : [("", Call.words(input))] }
        let names = (order ?? []).filter { fields[$0] != nil }
        return (names + fields.keys.filter { !names.contains($0) }.sorted()).compactMap { name in
            let text = Call.words(fields[name]!)
            return text.isEmpty ? nil : (name, text)
        }
    }

    package static func words(_ value: Value) -> String {
        switch value {
        case .null: ""
        case .list(let items): items.map(words).joined(separator: ", ")
        case .record(let fields): fields["imageType"] == nil
            ? fields.sorted { $0.key < $1.key }.map { ($0.key, words($0.value)) }.filter { !$0.1.isEmpty }.map { "\($0) \($1)" }.joined(separator: ", ")
            : "a picture"
        default: value.text
        }
    }
}

extension String {
    fileprivate func trimmingSuffix(_ end: String) -> String { hasSuffix(end) ? String(dropLast(end.count)) : self }
}

extension World {
    /// Starts an agent, or carries on with the run that is still open for the same input since yesterday.
    ///
    /// For places that start an agent and can be closed at any moment, such as a Shortcut: when it is started again, no
    /// change is made twice. Once the run has ended, the next call starts a new one.
    @discardableResult
    public func startOnce<Input, Output>(_ agent: Agent<Input, Output>, _ input: Input, for person: Person = .owner) async throws -> Run<Output> {
        try await Run(driveWhenFree(open(agent, input, for: person)))
    }

    /// The open run for this input, or a new one. Doesn't start it.
    package func open<Input, Output>(_ agent: Agent<Input, Output>, _ input: Input, for person: Person) async throws -> String {
        let value = try Value(encoding: input), mark = Fingerprint(of: [.string(agent.name), .string(person.id), value] as [Value])
        let day = Int(now().timeIntervalSince1970 / 86400)
        func id(_ day: Int, _ number: Int) -> String { "once_\(FileStore.safe(agent.name))_\(mark)_\(day)_\(number)" }
        var number = 0
        for day in [day - 1, day] {
            number = 0
            while let run = try await store.load(id(day, number)) {
                if run.status != .done, run.status != .failed { return run.id }
                number += 1
            }
        }
        do {
            return try await create(agent, input, for: person, id: id(day, number))
        } catch StoreError.alreadyExists(let id) {
            return id
        }
    }

    /// Waits when someone else has the run. After a crash that takes up to 30 seconds.
    package func driveWhenFree(_ run: String) async throws -> SavedRun {
        let end = Date(timeIntervalSinceNow: 40)
        while true {
            do { return try await drive(run) } catch StoreError.busy where Date() < end { try await Task.sleep(for: .milliseconds(300)) }
        }
    }

    /// The newest run of an agent that was cut off, paused or is asking something.
    package func open(of agent: String, for person: Person) async throws -> SavedRun? {
        var found: [SavedRun] = []
        for id in try await store.ready(limit: 100) + questions(for: person).map(\.run) {
            if let run = try await store.load(id), run.agent.name == agent, run.person == person, run.chat == nil { found.append(run) }
        }
        return found.max { $0.startedAt < $1.startedAt }
    }
}
