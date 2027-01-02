import Foundation

/// Makes a request smaller until it fits its model.
///
/// `next` can't count tokens. The driver does, saves `tooLong(by:)`, and `next` picks the next smaller form. So a run
/// that is carried on, explained or replayed comes to the same form again.
package enum Fit {
    /// Roughly how many tokens a text is. A little too many rather than too few.
    static func tokens(_ text: String) -> Int {
        var plain = 0, other = 0
        for byte in text.utf8 { if byte < 128 { plain += 1 } else { other += 1 } }
        return (plain * 2 + 6) / 7 + (other + 1) / 2
    }

    static func tokens(_ request: ModelRequest) -> Int {
        var total = tokens(Wording.instructions(request)) + tokens(Wording.opening(request).text) + Wording.opening(request).images.count * 1000
        for said in Wording.past(request) { total += tokens(said.text) + 6 }
        total += request.tools.map(tokens).reduce(0, +)
        for turn in request.turns {
            if case .calls(let calls) = turn.reply.content { total += calls.map { tokens($0.tool + $0.input.json) + 10 }.reduce(0, +) }
            total += turn.results.map { tokens($0.text) + 10 }.reduce(0, +)
        }
        if request.wants != .text, request.wants != .nothing { total += tokens(request.wants.schema.json) }
        return total
    }

    static func tokens(_ tool: Contract) -> Int { tokens(tool.name + tool.about + tool.takes.schema.json) + 20 }

    /// What has to stay free for the reply.
    package static func room(_ holds: Int) -> Int { min(1000, holds / 5) }

    // MARK: Tool results

    /// Opens a result that was cut. `next` answers it from the saved events.
    static let open = Contract(
        name: "open_result", about: "Shows one shortened result in full again. Give its number.", does: .calculates, sends: .nowhere,
        resultMayReach: nil, afterCrash: nil, takes: .text, gives: .text)

    private static func name(_ turn: Int, _ index: Int) -> String { "\(turn + 1).\(index + 1)" }

    /// The full text of a result that was cut.
    static func opened(_ name: String, in turns: [ModelRequest.Turn]) -> String? {
        for (turn, one) in turns.enumerated() {
            for (index, result) in one.results.enumerated() where Self.name(turn, index) == name.trimmingCharacters(in: .whitespaces) { return result.text }
        }
        return nil
    }

    /// Cuts the results of earlier reads to one line, the oldest first. The newest turn and every change stay whole.
    static func cutResults(_ request: inout ModelRequest, _ need: inout Int) {
        guard need > 0, request.turns.count > 1 else { return }
        var turns = request.turns
        var isCut = false
        for (number, turn) in turns.dropLast().enumerated() {
            guard need > 0, case .calls(let calls) = turn.reply.content else { continue }
            var results = turn.results
            for (index, result) in results.enumerated() where need > 0 {
                let isRead = request.tools.first { $0.name == calls[index].tool }?.does != .changes
                guard isRead, tokens(result.text) > 60 else { continue }
                let short = "\(result.text.prefix(100).replacingOccurrences(of: "\n", with: " "))… (shortened. Number \(name(number, index)) in \(open.name) shows it all)"
                need -= tokens(result.text) - tokens(short)
                results[index] = .init(id: result.id, text: short, isError: result.isError)
                isCut = true
            }
            turns[number] = .init(reply: turn.reply, results: results)
        }
        guard isCut else { return }
        need += tokens(open)
        // Services check that what they sent comes back in an unchanged conversation. This one has changed.
        request.turns = turns.map { .init(reply: ModelReply($0.reply.content, model: $0.reply.model), results: $0.results) }
        request.tools.append(open)
    }

    // MARK: What is known

    /// Leaves out what matters least. Memories arrive with the most relevant first.
    static func dropKnown(_ request: inout ModelRequest, _ need: inout Int) {
        guard need > 0, case .list(var items)? = request.conversation?.knowing else { return }
        while need > 0, let last = items.popLast() { need -= tokens(last.json) + 1 }
        request.conversation?.knowing = .list(items)
    }

    /// Leaves out the recapped facts that have the least to do with the newest message, and the oldest of those first.
    static func dropFacts(_ request: inout ModelRequest, _ need: inout Int) {
        guard need > 0, var facts = request.conversation?.recap, !facts.isEmpty else { return }
        let wanted = words(request.about?["text"]?.text ?? "")
        let order = facts.indices.sorted { a, b in
            let one = words(facts[a]).intersection(wanted).count, two = words(facts[b]).intersection(wanted).count
            return one == two ? a < b : one < two
        }
        var gone: Set<Int> = []
        for index in order where need > 0 {
            need -= tokens(facts[index]) + 2
            gone.insert(index)
        }
        facts = facts.indices.filter { !gone.contains($0) }.map { facts[$0] }
        request.conversation?.recap = facts.isEmpty ? nil : facts
    }

    static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 2 }.map { String($0.prefix(6)) })
    }

    // MARK: Older messages

    /// Splits what was said into an older part to recap and a newer one to keep. Open questions are always kept.
    static func split(_ past: [Said], saving need: Int) -> (old: [Said], new: [Said]) {
        let sizes = past.map { tokens($0.text) + 6 }
        // Half at once, so that a chat isn't recapped again for every message.
        let goal = max(need + 150, sizes.reduce(0, +) / 2)
        var saved = 0, end = 0
        while end < past.count, saved < goal { saved += sizes[end]; end += 1 }
        let isNote: (Said) -> Bool = { $0.who == .note && $0.text.hasPrefix(Conversation.waiting) }
        return (past[..<end].filter { !isNote($0) }, past[..<end].filter(isNote) + past[end...])
    }

    static func written(_ lines: [Said]) -> String {
        lines.map { line in
            switch line.who {
            case .person: "Person: \(line.text)"
            case .agent: "Assistant: \(line.text)"
            case .note: "(\(line.text))"
            }
        }.joined(separator: "\n")
    }

    // MARK: Long material

    /// Cuts a text at line ends, or at spaces, into parts of at most this many tokens.
    static func pieces(_ text: String, of size: Int) -> [String] {
        var pieces: [String] = [], now = "", used = 0
        func close() {
            if !now.isEmpty { pieces.append(now) }
            now = ""
            used = 0
        }
        func add(_ part: Substring, _ end: String) {
            let count = tokens(String(part)) + 1
            if used + count > size { close() }
            now += part + end
            used += count
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if tokens(String(line)) < size { add(line, "\n"); continue }
            for word in line.split(separator: " ") {
                var rest = word
                while tokens(String(rest)) >= size { add(rest.prefix(size), ""); rest = rest.dropFirst(size) }
                add(rest, " ")
            }
            now += "\n"
        }
        close()
        return pieces
    }
}

/// The steps that turn older messages into a list of facts.
enum Recap {
    static let prompt = """
    This is an earlier part of a conversation. List what someone has to know to carry it on: facts about the person, names, \
    numbers, dates, wishes, decisions, promises and open questions. Write each as one short sentence that makes sense on its \
    own, such as "The person's dog is called Rex". Leave out greetings, and anything that is only chat.
    """

    /// Takes the facts known so far, the lines that come after them, and how many facts may stay.
    static let agent: Blueprint = {
        let input = Expr.local("input")
        return Blueprint(
            name: "recap", about: "Turns the older part of a chat into a list of facts.", input: "input", file: "",
            takes: .record("RecapInput", about: "", [.init("facts", "", .list(.text)), .init("lines", "", .text), .init("most", "", .integer)]),
            gives: .list(.text),
            steps: [
                .ask(.literal(.string(prompt)), about: .field(input, "lines"), as: .list(.text), by: .small, long: .inPieces, save: "new", line: 1),
                .set("all", .math(.plus, .field(input, "facts"), .local("new"))),
                .when([.test(.less(.field(input, "most"), .field(.local("all"), "count")))], then: [
                    .ask(.join([.literal("Make this list shorter: at most "), .field(input, "most"), .literal(" sentences. Join facts that belong together, drop what a later fact replaced, and keep every name, number and date.")]),
                         about: .local("all"), as: .list(.text), by: .small, long: nil, save: "short", line: 2),
                    .finish(.local("short")),
                ], else: [], line: 2),
                .finish(.local("all")),
            ])
    }()
}
