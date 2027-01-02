/// Something to fix, with where it is and what to do about it.
public struct Problem: Codable, Sendable, Hashable, CustomStringConvertible {
    public let line: Int
    public let problem: String
    public let fix: String
    public init(line: Int, problem: String, fix: String) {
        self.line = line
        self.problem = problem
        self.fix = fix
    }

    public var description: String { (line > 0 ? "line \(line): " : "") + "\(problem). \(fix)." }
}

/// Thrown instead of starting an agent that can't work in this world.
public struct Problems: Error, Sendable, CustomStringConvertible {
    public let problems: [Problem]
    public init(_ problems: [Problem]) { self.problems = problems }
    public var description: String { problems.map(\.description).joined(separator: "\n") }
}

/// What an agent can do, known before it runs.
public struct Facts: Codable, Sendable, Hashable {
    public struct Leaving: Codable, Sendable, Hashable {
        public let line: Int
        /// The tool or model that sends it.
        public let by: String
        public let to: Reach
        /// Whether a person sees it first.
        public let afterYes: Bool
    }

    /// Tools that change something, and may be used.
    public internal(set) var changes: Set<String> = []
    public internal(set) var reads: Set<String> = []
    /// Ordinary functions. They run in this process and are trusted to only work something out.
    public internal(set) var calculates: Set<String> = []
    /// Everything that sends information out of this app or server.
    public internal(set) var leaves: [Leaving] = []
    /// About how many tokens the longest instructions have, with their tools. A phone's model may take 4,096 in all.
    public internal(set) var fixedTokens = 0
    /// The fewest model replies a run needs.
    public internal(set) var fewestReplies = 0
    /// The most it can use, or nil if that depends on the length of a list.
    public internal(set) var mostReplies: Int? = 0
}

extension World {
    /// Finds everything that would stop this agent from working here, without running it.
    public func check(_ agent: some AnyAgent) -> [Problem] { check(agent.blueprint) }

    func check(_ agent: Blueprint) -> [Problem] {
        var inspector = Inspector(world: self)
        inspector.inspect(agent)
        if limits.dollarsPerMonth != nil {
            for (role, model) in models where model.price == nil {
                inspector.add(0, "The price of the .\(role.rawValue) model isn't known, so its cost can't be limited", "Give it a price: `price: Price(input: 2, output: 10)`, in dollars for a million tokens")
            }
        }
        var seen: Set<Problem> = []
        return inspector.problems.filter { seen.insert($0).inserted }.sorted { $0.line < $1.line }
    }

    /// What this agent can change, read and send when it runs here.
    public func facts(_ agent: some AnyAgent) -> Facts {
        var inspector = Inspector(world: self)
        inspector.inspect(agent.blueprint)
        return inspector.facts
    }
}

/// Walks the steps with shapes and limits in place of values.
private struct Inspector {
    struct Known {
        /// Nil when a problem was already reported.
        var shape: Shape?
        var limit: Reach = .anywhere

        /// The shape of two results that stand for one value. `return nil` says nothing about it.
        static func shape(_ one: Known?, _ other: Known?) -> Shape? {
            one?.shape == .nothing ? other?.shape ?? .nothing : one?.shape ?? other?.shape
        }
    }

    let world: World
    var problems: [Problem] = []
    var facts = Facts()
    var reason: Reach = .anywhere

    mutating func add(_ line: Int, _ problem: String, _ fix: String) { problems.append(Problem(line: line, problem: problem, fix: fix)) }

    mutating func inspect(_ agent: Blueprint) {
        var locals = [agent.input: Known(shape: agent.takes, limit: world.rules.mayReach)]
        _ = walk(agent.steps, &locals)
    }

    /// Returns what the steps give back, if they give anything.
    mutating func walk(_ steps: [Step], _ locals: inout [String: Known]) -> Known? {
        var result: Known?
        for step in steps {
            let before = reason
            if let found = take(step, &locals) {
                result = Known(shape: Known.shape(result, found), limit: (result?.limit ?? .anywhere).intersection(found.limit))
            }
            if !step.canLeave { reason = before }
        }
        return result
    }

    mutating func take(_ step: Step, _ locals: inout [String: Known]) -> Known? {
        let line = step.line
        switch step {
        case .set(let name, let value): locals[name] = look(value, locals, line)
        case .finish(let value):
            var known = look(value, locals, line)
            known.limit.formIntersection(reason)
            return known
        case .require(let test, let why, _):
            reason.formIntersection(look(test, locals, line).limit)
            _ = look(why, locals, line)
        case .call(.tool(let contract), let input, let name, _):
            let known = look(input, locals, line)
            use(contract, known.limit, line)
            if let name { locals[name] = Known(shape: contract.gives, limit: known.limit.intersection(contract.resultMayReach ?? world.rules.mayReach)) }
        case .call(.agent(let agent), let input, let name, _):
            var inner = [agent.input: look(input, locals, line)]
            let result = walk(agent.steps, &inner)
            if let name { locals[name] = Known(shape: agent.gives, limit: result?.limit ?? .anywhere) }
        case .ask(let prompt, let about, let shape, let role, _, let name, _):
            let limit = material(prompt, about, locals, line)
            model(role, limit, line)
            fit(prompt, [], shape, role, line)
            count(1, 1)
            if let name { locals[name] = Known(shape: shape, limit: limit) }
        case .pursue(let goal, let about, let tools, let most, let shape, let role, let name, _):
            var limit = material(goal, about, locals, line)
            if most < 1 { add(line, "`atMost` is \(most), so nothing would happen", "Allow at least 1 reply") }
            if tools.isEmpty { add(line, "`pursue` has no tools", "Use `ask`, or list tools in `with:`") }
            for contract in tools {
                if contract.does == .reads { limit.formIntersection(contract.resultMayReach ?? world.rules.mayReach) }
            }
            for contract in tools { use(contract, limit, line) }
            model(role, limit, line)
            fit(goal, tools, shape, role, line)
            count(1, most)
            if let name { locals[name] = Known(shape: shape, limit: limit) }
        case .reply(let instructions, let message, let knowing, let tools, let most, let role, let name, _):
            var limit = material(instructions, message, locals, line)
            if let knowing { limit.formIntersection(look(knowing, locals, line).limit) }
            if most < 1 { add(line, "`atMost` is \(most), so nothing would be said", "Allow at least 1 reply") }
            for contract in tools {
                if contract.does == .reads { limit.formIntersection(contract.resultMayReach ?? world.rules.mayReach) }
            }
            for contract in tools { use(contract, limit, line) }
            model(role, limit, line)
            fit(instructions, tools, .text, role, line)
            count(1, tools.isEmpty ? 1 : most)
            if let name { locals[name] = Known(shape: .text, limit: limit) }
        case .pause(let until, let seconds, _):
            if let value = until ?? seconds { _ = look(value, locals, line) }
        case .when(let conditions, let then, let otherwise, _):
            var inner = locals
            for condition in conditions {
                switch condition {
                case .test(let test): reason.formIntersection(look(test, inner, line).limit)
                case .bind(let name, let value):
                    var known = look(value, inner, line)
                    reason.formIntersection(known.limit)
                    known.shape = known.shape?.unwrapped
                    inner[name] = known
                }
            }
            if then.isEmpty {
                var other = locals
                let result = branches([{ $0.walk(otherwise, &other) }, { _ in nil }])
                locals = inner
                return result
            }
            var other = locals
            return branches([{ $0.walk(then, &inner) }, { $0.walk(otherwise, &other) }])
        case .choose(let subject, let cases, let otherwise, _):
            let known = look(subject, locals, line)
            reason.formIntersection(known.limit)
            if case .choice(let type, let names)? = known.shape?.unwrapped {
                for case .literal(.string(let value)) in cases.flatMap(\.values) where !names.contains(value) {
                    add(line, "\(type) has no case called \(value)", "Use \(names.joined(separator: ", "))")
                }
            }
            let start = locals
            let all = cases.map(\.steps) + [otherwise ?? []]
            return branches(all.map { steps in { inspector in
                var inner = start
                return inspector.walk(steps, &inner)
            } })
        case .each(let name, let items, let body, _):
            let list = look(items, locals, line)
            var inner = locals
            reason.formIntersection(list.limit)
            if case .list(let item)? = list.shape?.unwrapped { inner[name] = Known(shape: item, limit: list.limit) } else { inner[name] = Known(shape: nil, limit: list.limit) }
            var fixed: Int?
            if case .range(.literal(.int(let low)), .literal(.int(let high)), let closed) = items { fixed = max(0, high - low + (closed ? 1 : 0)) }
            return times(fixed) { $0.walk(body, &inner) }
        case .collect(let items, let parameter, let body, let name, _):
            let list = look(items, locals, line)
            var inner = locals
            inner[parameter] = Known(shape: nil, limit: list.limit)
            if case .list(let item)? = list.shape?.unwrapped { inner[parameter]?.shape = item }
            let one = times(nil) { $0.walk(body, &inner) }
            if let name { locals[name] = Known(shape: one?.shape.map { .list($0.unwrapped) }, limit: list.limit.intersection(one?.limit ?? .anywhere)) }
        case .improve(let start, let limit, let parameter, let body, let name, _):
            var known = look(start, locals, line)
            var inner = locals
            inner[parameter] = known
            let better = times(limit) { $0.walk(body, &inner) }
            known.limit.formIntersection(better?.limit ?? .anywhere)
            if let name { locals[name] = known }
        case .attempt(let first, let second, let name, _):
            var one = locals, two = locals
            let before = facts
            let a = walk(first, &one)
            facts.fewestReplies = before.fewestReplies
            let b = walk(second, &two)
            facts.fewestReplies = before.fewestReplies
            if let name { locals[name] = Known(shape: Known.shape(a, b) ?? .nothing, limit: (a?.limit ?? .anywhere).intersection(b?.limit ?? .anywhere)) }
        }
        return nil
    }

    // MARK: Counting

    private mutating func count(_ fewest: Int, _ most: Int) {
        facts.fewestReplies += fewest
        facts.mostReplies = facts.mostReplies.map { $0 + most }
    }

    /// Only one of these happens.
    private mutating func branches(_ all: [(inout Inspector) -> Known?]) -> Known? {
        let start = facts
        var low = Int.max
        var high: Int? = 0
        var result: Known?
        for branch in all {
            facts.fewestReplies = 0
            facts.mostReplies = 0
            if let found = branch(&self) {
                result = Known(shape: Known.shape(result, found), limit: (result?.limit ?? .anywhere).intersection(found.limit))
            }
            low = min(low, facts.fewestReplies)
            high = high.flatMap { high in facts.mostReplies.map { max(high, $0) } }
        }
        facts.fewestReplies = start.fewestReplies + (low == .max ? 0 : low)
        facts.mostReplies = start.mostReplies.flatMap { before in high.map { before + $0 } }
        return result
    }

    /// Happens up to `most` times, or any number of times if that is nil.
    private mutating func times(_ most: Int?, _ body: (inout Inspector) -> Known?) -> Known? {
        let start = facts
        facts.mostReplies = 0
        let result = body(&self)
        let once = facts.mostReplies
        facts.fewestReplies = start.fewestReplies
        facts.mostReplies = start.mostReplies.flatMap { before in once.flatMap { once in once == 0 ? before : most.map { before + $0 * once } } }
        return result
    }

    // MARK: Tools and models

    private mutating func material(_ prompt: Expr, _ about: Expr?, _ locals: [String: Known], _ line: Int) -> Reach {
        var limit = look(prompt, locals, line).limit.intersection(reason)
        if let about { limit.formIntersection(look(about, locals, line).limit) }
        return limit
    }

    private mutating func model(_ role: Role, _ limit: Reach, _ line: Int) {
        guard let reach = world.rules.models[role] else {
            return add(line, "\(world.name) has no model for .\(role.rawValue)", "Add `.\(role.rawValue):` to World(\"\(world.name)\", models: …)")
        }
        if !reach.isSubset(of: limit) {
            let failure = Privacy.blocked("the .\(role.rawValue) model", reach, limit, line)
            add(line, failure.problem, failure.fix)
        }
        if reach != .nowhere { leave(line, "the .\(role.rawValue) model", reach, afterYes: false) }
    }

    /// What is always in the prompt has to leave room for the material, the conversation and the reply.
    private mutating func fit(_ prompt: Expr, _ tools: [Contract], _ wants: Shape, _ role: Role, _ line: Int) {
        let size = Fit.tokens(Wording.system) + Fit.tokens(prompt.fixedText) + tools.map(Fit.tokens).reduce(0, +) + (wants == .text || wants == .nothing ? 0 : Fit.tokens(wants.schema.json))
        facts.fixedTokens = max(facts.fixedTokens, size)
        guard let holds = world.rules.holds[role], size > holds * 6 / 10 else { return }
        add(line, "The instructions and tools are about \(size) tokens, and the .\(role.rawValue) model takes \(holds) in all", "Use fewer tools here, shorter descriptions, or a larger model with `by:`")
    }

    private mutating func use(_ contract: Contract, _ before: Reach, _ line: Int) {
        let limit = before.intersection(reason)
        if contract.does == .calculates {
            facts.calculates.insert(contract.name)
            return
        }
        if contract.does == .changes { facts.changes.insert(contract.name) } else { facts.reads.insert(contract.name) }
        if contract.sends != .nowhere { leave(line, contract.name, contract.sends, afterYes: world.rules.needsYes(contract)) }
        if contract.memory != nil {
            if !(world.store is any FactStore) { add(line, "\(world.name) has a store that can't remember facts", "Use FileStore or PostgresStore, or make your store a FactStore") }
            return
        }
        if let provided = world.provided[contract.name] {
            if provided.contract != contract {
                add(line, "\(world.name) provides a different version of \(contract.name)", "Declare the tool once and use that one in both the agent and the World")
            }
        } else {
            add(line, "\(world.name) doesn't provide \(contract.name)", "Add .providing(\(contract.name)) { input in … } to World(\"\(world.name)\")")
        }
        if !contract.sends.isSubset(of: limit), !world.rules.needsYes(contract) {
            let failure = Privacy.blocked(contract.name, contract.sends, limit, line)
            add(line, failure.problem, failure.fix)
        }
    }

    private mutating func leave(_ line: Int, _ by: String, _ to: Reach, afterYes: Bool) {
        let one = Facts.Leaving(line: line, by: by, to: to, afterYes: afterYes)
        if !facts.leaves.contains(one) { facts.leaves.append(one) }
    }

    // MARK: Expressions

    private mutating func look(_ value: Expr, _ locals: [String: Known], _ line: Int) -> Known {
        var limit = Reach.anywhere
        func part(_ inspector: inout Inspector, _ part: Expr) -> Shape? {
            let known = inspector.look(part, locals, line)
            limit.formIntersection(known.limit)
            return known.shape
        }
        let shape: Shape?
        switch value {
        case .literal(let value): shape = value.roughShape
        case .local(let name): return locals[name] ?? Known(shape: nil)
        case .field(let base, let name): shape = field(name, of: part(&self, base), line)
        case .item(let base, let index):
            _ = part(&self, index)
            if case .list(let item)? = part(&self, base)?.unwrapped { shape = item } else { shape = nil }
        case .list(let items): shape = items.map { part(&self, $0) }.first.flatMap { $0.map(Shape.list) }
        case .range(let low, let high, _):
            _ = part(&self, low)
            _ = part(&self, high)
            shape = .list(.integer)
        case .new(let type, let given):
            for one in given { _ = part(&self, one.value) }
            create(type, given.map(\.name), line)
            shape = type
        case .join(let parts):
            for one in parts { _ = part(&self, one) }
            shape = .text
        case .not(let one):
            _ = part(&self, one)
            shape = .bool
        case .equal(let left, let right):
            let a = part(&self, left)?.unwrapped, b = part(&self, right)?.unwrapped
            compare(a, right, line)
            compare(b, left, line)
            shape = .bool
        case .both(let left, let right), .less(let left, let right):
            _ = part(&self, left)
            _ = part(&self, right)
            shape = .bool
        case .either(let left, let right):
            let a = part(&self, left), b = part(&self, right)
            shape = b?.isOptional == true ? a : a?.unwrapped ?? b
        case .pick(let test, let yes, let no):
            _ = part(&self, test)
            let a = part(&self, yes), b = part(&self, no)
            shape = a == .nothing ? b : a
        case .math(_, let left, let right):
            let a = part(&self, left), b = part(&self, right)
            shape = a == .number || b == .number ? .number : a
        }
        return Known(shape: shape, limit: limit)
    }

    private mutating func compare(_ shape: Shape?, _ other: Expr, _ line: Int) {
        guard case .choice(let type, let names)? = shape, case .literal(.string(let value)) = other, !names.contains(value) else { return }
        add(line, "\(type) has no case called \(value)", "Use \(names.joined(separator: ", "))")
    }

    private mutating func field(_ name: String, of base: Shape?, _ line: Int) -> Shape? {
        guard let base else { return nil }
        switch (base.unwrapped, name) {
        case (.record(let type, _, let fields), _):
            if let found = fields.first(where: { $0.name == name }) {
                return base.isOptional && !found.shape.isOptional ? .optional(found.shape) : found.shape
            }
            add(line, "\(type).\(name) is computed, so a saved step can't read it", "Use a stored field (\(fields.map(\.name).joined(separator: ", "))), or work it out in an ordinary function")
        case (.list, "count"), (.text, "count"): return .integer
        case (.list, "isEmpty"), (.text, "isEmpty"): return .bool
        case (.list(let item), "first"), (.list(let item), "last"): return item.isOptional ? item : .optional(item)
        default:
            add(line, "`.\(name)` can't be read from \(base.name) in a step", "Lists have count, isEmpty, first and last. Work anything else out in an ordinary function")
        }
        return nil
    }

    private mutating func create(_ type: Shape, _ given: [String], _ line: Int) {
        guard case .record(let name, _, let fields) = type else { return }
        let known = Set(fields.map(\.name))
        for one in given where !known.contains(one) {
            add(line, "\(name) has no stored field called \(one)", "Create it with its fields: \(fields.map(\.name).joined(separator: ", "))")
        }
        for field in fields where !field.shape.isOptional && !given.contains(field.name) {
            add(line, "\(name)(…) leaves out \(field.name)", "Give \(field.name) a value here. Default values don't apply inside a step")
        }
    }
}

extension Expr {
    /// The text in it that is known before a run.
    var fixedText: String {
        switch self {
        case .literal(let value): value.text
        case .join(let parts), .list(let parts): parts.map(\.fixedText).joined()
        default: ""
        }
    }
}

extension Value {
    /// The shape of a constant, as far as it can be told from the value.
    var roughShape: Shape? {
        switch self {
        case .null: .nothing
        case .bool: .bool
        case .int: .integer
        case .number: .number
        case .string: .text
        case .list(let items): items.first?.roughShape.map(Shape.list)
        case .record: nil
        }
    }
}
