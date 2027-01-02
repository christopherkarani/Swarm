import SwiftSyntax
import SwiftSyntaxMacros

/// Rewrites statements as `Step` values and expressions as `Expr` values, both as Swift source.
final class StepCompiler {
    private let context: any MacroExpansionContext
    private var scope: Set<String>
    private var temporaries = 0
    /// Why a call can't be lifted out of the expression being read, or nil if it can.
    private var fixedOrder: String?
    private(set) var failed = false

    init(context: any MacroExpansionContext, scope: Set<String>) {
        self.context = context
        self.scope = scope
    }

    private func fail(_ node: some SyntaxProtocol, _ id: String, _ message: String) {
        failed = true
        context.fail(node, id, message)
    }

    private func line(_ node: some SyntaxProtocol) -> String {
        context.location(of: node, at: .afterLeadingTrivia, filePathMode: .fileID)?.line.trimmedDescription ?? "0"
    }

    private func file(_ node: some SyntaxProtocol) -> String {
        context.location(of: node, at: .afterLeadingTrivia, filePathMode: .fileID)?.file.trimmedDescription ?? "\"\""
    }

    // MARK: Statements

    /// A closure's statements. A closure with a single expression returns it, as in Swift.
    func body(_ items: CodeBlockItemListSyntax) -> [String] {
        let outer = scope
        defer { scope = outer }
        return items.flatMap { statement($0, returnsValue: items.count == 1) }
    }

    private func block(_ items: CodeBlockItemListSyntax, returnsValue: Bool = false) -> [String] {
        let outer = scope
        defer { scope = outer }
        return items.flatMap { statement($0, returnsValue: returnsValue && items.count == 1) }
    }

    private func statement(_ item: CodeBlockItemSyntax, returnsValue: Bool) -> [String] {
        switch item.item {
        case .decl(let declaration): return declare(declaration)
        case .stmt(let statement): return control(statement, returnsValue: returnsValue)
        case .expr(let expression): return bare(expression, returnsValue: returnsValue)
        }
    }

    private func declare(_ declaration: DeclSyntax) -> [String] {
        guard let variable = declaration.as(VariableDeclSyntax.self) else {
            fail(declaration, "declaration", "Only `let` can be declared inside an agent. Move this next to the agent.")
            return []
        }
        guard variable.bindingSpecifier.text == "let" else {
            fail(variable.bindingSpecifier, "var", "An agent has no `var`, because every step is saved. Use `let` with a new name, `improve(value, atMost: 3) { … }` to rework something, or work it out in an ordinary function next to the agent, and call that.")
            return []
        }
        var steps: [String] = []
        for binding in variable.bindings {
            guard let value = binding.initializer?.value else {
                fail(binding, "let-value", "Give this `let` its value on the same line. For a choice, use `a ? b : c` or put the rest of the work inside the `if`.")
                return []
            }
            let name: String?
            if let identifier = binding.pattern.as(IdentifierPatternSyntax.self) {
                name = identifier.identifier.text
            } else if binding.pattern.is(WildcardPatternSyntax.self) {
                name = nil
            } else {
                fail(binding.pattern, "let-shape", "Give this one name, and read its fields: `let pair = …`, then `pair.first`.")
                return []
            }
            if let branch = value.as(IfExprSyntax.self) {
                fail(branch, "if-value", "Use `condition ? a : b` for a value, or put the rest of the work inside the `if`.")
                return []
            }
            if let branch = value.as(SwitchExprSyntax.self) {
                fail(branch, "switch-value", "A `switch` can't give a `let` its value here. Put the rest of the work inside each case.")
                return []
            }
            steps += assign(value, to: name)
            if let name { scope.insert(name) }
        }
        return steps
    }

    private func assign(_ value: ExprSyntax, to name: String?) -> [String] {
        var steps: [String] = []
        let save = name.map { "\"\($0)\"" } ?? "nil"
        if let effect = effect(value, save: save, &steps) { return steps + [effect] }
        let result = expression(value, &steps)
        return name == nil ? steps : steps + [".set(\(save), \(result))"]
    }

    private func bare(_ raw: ExprSyntax, returnsValue: Bool) -> [String] {
        if let branch = raw.as(IfExprSyntax.self) { return conditional(branch, returnsValue: returnsValue) }
        if let choice = raw.as(SwitchExprSyntax.self) { return choose(choice, returnsValue: returnsValue) }
        if let assignment = strip(raw).as(InfixOperatorExprSyntax.self), assignment.operator.is(AssignmentExprSyntax.self) {
            guard assignment.leftOperand.is(DiscardAssignmentExprSyntax.self) else {
                fail(assignment, "assignment", "A saved value can't be changed. Give the new value its own name: `let updated = …`.")
                return []
            }
            return assign(assignment.rightOperand, to: nil)
        }
        if let call = strip(raw).as(FunctionCallExprSyntax.self), call.calledExpression.trimmedDescription == "require" {
            return require(call)
        }
        var steps: [String] = []
        if returnsValue {
            let result = expression(raw, &steps)
            return steps + [".finish(\(result))"]
        }
        if let effect = effect(raw, save: "nil", &steps) { return steps + [effect] }
        _ = expression(raw, &steps)
        if !failed { fail(raw, "unused", "This value isn't used. Give it a name with `let`, or `return` it.") }
        return []
    }

    private func control(_ statement: StmtSyntax, returnsValue: Bool) -> [String] {
        if let wrapped = statement.as(ExpressionStmtSyntax.self) { return bare(wrapped.expression, returnsValue: returnsValue) }
        if let loop = statement.as(ForStmtSyntax.self) { return each(loop) }
        if let guarded = statement.as(GuardStmtSyntax.self) {
            var steps: [String] = []
            // Names bound by `guard let` stay in scope after it.
            let conditions = conditions(guarded.conditions, &steps, keepingScope: true)
            let otherwise = block(guarded.body.statements)
            return steps + [".when([\(conditions)], then: [], else: [\(list(otherwise))], line: \(line(guarded)))"]
        }
        if let returned = statement.as(ReturnStmtSyntax.self) {
            var steps: [String] = []
            let result = returned.expression.map { expression($0, &steps) } ?? ".literal(.null)"
            return steps + [".finish(\(result))"]
        }
        if statement.is(WhileStmtSyntax.self) || statement.is(RepeatStmtSyntax.self) {
            fail(statement, "endless", "An agent can't loop without a limit. Use `for` over a list, `improve(value, atMost: 3) { … }` to rework something, or `pursue(…, atMost: 8)` for an open goal.")
        } else if statement.is(DoStmtSyntax.self) {
            fail(statement, "do-catch", "Use `try await attempt { … } otherwise: { … }` instead of `do` and `catch`.")
        } else if statement.is(ThrowStmtSyntax.self) {
            fail(statement, "throw", "Use `try require(condition, \"why\")` to stop, or to fall through to `otherwise`.")
        } else if statement.is(BreakStmtSyntax.self) || statement.is(ContinueStmtSyntax.self) {
            fail(statement, "jump", "`break` and `continue` aren't steps. Put the condition in an `if` around the work.")
        } else {
            fail(statement, "statement", "This can't be saved as a step. An agent can use let, if, guard, switch, for, return, tools, ask, pursue, reply, wait, collect, improve, attempt and require. Put calculations in an ordinary function next to the agent, and everything else in a Tool.")
        }
        return []
    }

    private func each(_ loop: ForStmtSyntax) -> [String] {
        guard loop.whereClause == nil else {
            fail(loop.whereClause!, "for-where", "Put this condition in an `if` inside the loop.")
            return []
        }
        var name = "_"
        if let identifier = loop.pattern.as(IdentifierPatternSyntax.self) {
            name = identifier.identifier.text
        } else if !loop.pattern.is(WildcardPatternSyntax.self) {
            fail(loop.pattern, "for-shape", "Give each item one name, and read its fields inside the loop.")
            return []
        }
        var steps: [String] = []
        let items: String
        if let range = loop.sequence.as(InfixOperatorExprSyntax.self), let op = range.operator.as(BinaryOperatorExprSyntax.self)?.operator.text, op == "..." || op == "..<" {
            let low = expression(range.leftOperand, &steps), high = expression(range.rightOperand, &steps)
            items = ".range(\(low), \(high), closed: \(op == "..."))"
        } else {
            items = expression(loop.sequence, &steps)
        }
        let outer = scope
        scope.insert(name)
        defer { scope = outer }
        return steps + [".each(\"\(name)\", in: \(items), do: [\(list(block(loop.body.statements)))], line: \(line(loop)))"]
    }

    private func conditional(_ branch: IfExprSyntax, returnsValue: Bool) -> [String] {
        var steps: [String] = []
        let outer = scope
        let tests = conditions(branch.conditions, &steps, keepingScope: true)
        let then = block(branch.body.statements, returnsValue: returnsValue)
        scope = outer
        var otherwise: [String] = []
        switch branch.elseBody {
        case .codeBlock(let body)?: otherwise = block(body.statements, returnsValue: returnsValue)
        case .ifExpr(let next)?: otherwise = conditional(next, returnsValue: returnsValue)
        case nil: break
        }
        return steps + [".when([\(tests)], then: [\(list(then))], else: [\(list(otherwise))], line: \(line(branch)))"]
    }

    private func conditions(_ all: ConditionElementListSyntax, _ steps: inout [String], keepingScope: Bool) -> String {
        var parts: [String] = []
        for (index, element) in all.enumerated() {
            // A call in a later condition would run even when an earlier one is false.
            let before = fixedOrder
            if index > 0 { fixedOrder = "Move this call into its own `let` above the `if`, or nest a second `if`." }
            defer { fixedOrder = before }
            switch element.condition {
            case .expression(let test):
                parts.append(".test(\(expression(test, &steps)))")
            case .optionalBinding(let binding):
                guard let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text else {
                    fail(binding, "if-let-shape", "Give this one name: `if let clash = …`.")
                    return ""
                }
                let value = binding.initializer.map { expression($0.value, &steps) } ?? reference(name)
                parts.append(".bind(\"\(name)\", \(value))")
                scope.insert(name)
            default:
                fail(element, "condition", "Use a comparison or `if let` here. For an enum, use `switch` or `==`.")
                return ""
            }
        }
        return parts.joined(separator: ", ")
    }

    private func choose(_ choice: SwitchExprSyntax, returnsValue: Bool) -> [String] {
        var steps: [String] = []
        let subject = expression(choice.subject, &steps)
        var cases: [String] = []
        var fallback = "nil"
        for element in choice.cases {
            guard let item = element.as(SwitchCaseSyntax.self) else {
                fail(element, "switch-if", "`#if` can't be used inside a switch in an agent.")
                return []
            }
            let body = list(block(item.statements, returnsValue: returnsValue).filter { $0 != ".nothing" })
            switch item.label {
            case .default:
                fallback = "[\(body)]"
            case .case(let label):
                var values: [String] = []
                for pattern in label.caseItems {
                    guard pattern.whereClause == nil, let value = pattern.pattern.as(ExpressionPatternSyntax.self)?.expression else {
                        fail(pattern, "switch-shape", "Use plain cases such as `case .bill, .receipt:`. Read a value's fields with `if` inside the case.")
                        return []
                    }
                    values.append(expression(value, &steps))
                }
                cases.append(".init([\(values.joined(separator: ", "))], do: [\(body)])")
            }
        }
        return steps + [".choose(\(subject), [\(list(cases))], otherwise: \(fallback), line: \(line(choice)))"]
    }

    private func require(_ call: FunctionCallExprSyntax) -> [String] {
        var steps: [String] = []
        let arguments = Array(call.arguments)
        guard let test = arguments.first?.expression else { return [] }
        let condition = expression(test, &steps)
        let why = arguments.dropFirst().first.map { expression($0.expression, &steps) }
            ?? ".literal(.string(\"A requirement wasn't met\"))"
        return steps + [".require(\(condition), why: \(why), line: \(line(call)))"]
    }

    private func list(_ steps: [String]) -> String { steps.joined(separator: ",\n") }

    // MARK: Effects

    private func strip(_ expression: ExprSyntax) -> ExprSyntax {
        if let inner = expression.as(TryExprSyntax.self) {
            if let mark = inner.questionOrExclamationMark {
                fail(mark, "try-optional", "Use `try await`, and `attempt { … } otherwise: { … }` to carry on after a failure.")
            }
            return strip(inner.expression)
        }
        if let inner = expression.as(AwaitExprSyntax.self) { return strip(inner.expression) }
        return expression
    }

    /// The name at the start of `a.b.c`, or nil for anything that doesn't start with a name.
    private func root(_ expression: ExprSyntax) -> String? {
        if let reference = expression.as(DeclReferenceExprSyntax.self) { return reference.baseName.text }
        if let member = expression.as(MemberAccessExprSyntax.self), let base = member.base { return root(base) }
        return nil
    }

    private func typeName(_ expression: ExprSyntax) -> String? {
        guard let last = expression.as(DeclReferenceExprSyntax.self)?.baseName.text
            ?? expression.as(MemberAccessExprSyntax.self)?.declName.baseName.text,
            last.first?.isUppercase == true else { return nil }
        return expression.trimmedDescription
    }

    private static let ordinaryFunctions: Set<String> = [
        "print", "debugPrint", "dump", "NSLog", "sleep", "fatalError", "precondition", "assert",
    ]

    /// A model call, a tool call or another agent: one saved step.
    private func effect(_ raw: ExprSyntax, save: String, _ steps: inout [String]) -> String? {
        guard let call = strip(raw).as(FunctionCallExprSyntax.self), typeName(call.calledExpression) == nil else { return nil }
        let callee = call.calledExpression
        guard let root = root(callee), !scope.contains(root) else { return nil }
        let name = callee.trimmedDescription
        let at = line(raw)

        func argument(_ label: String) -> ExprSyntax? { call.arguments.first { $0.label?.text == label }?.expression }
        func closure(_ label: String?) -> ClosureExprSyntax? {
            if label == nil, let trailing = call.trailingClosure { return trailing }
            if let extra = call.additionalTrailingClosures.first(where: { $0.label.text == label }) { return extra.closure }
            return call.arguments.first { $0.label?.text == label && $0.expression.is(ClosureExprSyntax.self) }?
                .expression.as(ClosureExprSyntax.self)
        }

        switch name {
        case "ask", "pursue":
            guard let prompt = call.arguments.first?.expression else { return nil }
            let text = expression(prompt, &steps)
            let about = argument("about").map { expression($0, &steps) } ?? "nil"
            let type = argument("as")?.trimmedDescription ?? "String.self"
            let role = argument("by")?.trimmedDescription ?? ".standard"
            if name == "ask" {
                return ".ask(\(text), about: \(about), as: Swarm.__shape(\(type)), by: \(role), long: \(argument("long")?.trimmedDescription ?? "nil"), save: \(save), line: \(at))"
            }
            let tools = argument("with")?.trimmedDescription ?? "[]"
            let limit = argument("atMost")?.trimmedDescription ?? "8"
            return ".pursue(\(text), about: \(about), with: Swarm.__contracts(\(tools)), atMost: \(limit), as: Swarm.__shape(\(type)), by: \(role), save: \(save), line: \(at))"
        case "reply":
            guard let instructions = call.arguments.first?.expression, let message = argument("to") else { return nil }
            let text = expression(instructions, &steps), said = expression(message, &steps)
            let knowing = argument("knowing").map { expression($0, &steps) } ?? "nil"
            return ".reply(\(text), to: \(said), knowing: \(knowing), with: Swarm.__contracts(\(argument("with")?.trimmedDescription ?? "[]")), atMost: \(argument("atMost")?.trimmedDescription ?? "8"), by: \(argument("by")?.trimmedDescription ?? ".standard"), save: \(save), line: \(at))"
        case "recall", "remember", "forget":
            guard let memory = call.arguments.first?.expression else { return nil }
            // `forget(x)` can also be a tool of someone's own.
            if name != "recall", call.arguments.count < 2 { break }
            let input = name == "recall" ? argument("about").map { expression($0, &steps) } ?? ".literal(.null)" : expression(call.arguments.dropFirst().first!.expression, &steps)
            let more = name == "recall" ? ", \(argument("atMost")?.trimmedDescription ?? "30"), \(argument("by")?.trimmedDescription ?? ".standard")" : ""
            return ".call(Swarm.__\(name)(\(memory.trimmedDescription)\(more)), \(input), save: \(save), line: \(at))"
        case "wait":
            guard let first = call.arguments.first, let label = first.label?.text else { return nil }
            let value = expression(first.expression, &steps)
            if label == "until" { return ".pause(until: \(value), seconds: nil, line: \(at))" }
            let seconds = ["days": 86400, "hours": 3600, "minutes": 60][label] ?? 1
            return ".pause(until: nil, seconds: .math(.times, \(value), .literal(.int(\(seconds)))), line: \(at))"
        case "attempt":
            guard let first = closure(nil), let second = closure("otherwise") else { return nil }
            return ".attempt([\(list(body(first.statements)))], otherwise: [\(list(body(second.statements)))], save: \(save), line: \(at))"
        case "collect":
            guard let items = call.arguments.first?.expression, let work = closure(nil) else { return nil }
            let value = expression(items, &steps)
            let (parameter, inner) = nested(work)
            return ".collect(\(value), as: \"\(parameter)\", do: [\(list(inner))], save: \(save), line: \(at))"
        case "improve":
            guard let start = call.arguments.first?.expression, let rework = closure(nil) else { return nil }
            let value = expression(start, &steps)
            let (parameter, inner) = nested(rework)
            return ".improve(\(value), atMost: \(argument("atMost")?.trimmedDescription ?? "3"), as: \"\(parameter)\", do: [\(list(inner))], save: \(save), line: \(at))"
        case "require":
            fail(call, "require-value", "`require` stands on its own line: `try require(condition, \"why\")`.")
            return nil
        case "min", "max", "abs", "zip", "stride":
            fail(call, "generic-function", "`\(name)` can't be a step by itself. Call it in an ordinary function next to the agent, and call that.")
            return nil
        case let ordinary where Self.ordinaryFunctions.contains(ordinary):
            fail(call, "ordinary-function", "`\(ordinary)` can't be a step. Every step is already recorded in the run, so remove it, or call it inside a Tool.")
            return nil
        default: break
        }
        guard call.trailingClosure == nil else {
            fail(call, "closure", "A closure can't be saved as a step. Move this work into an ordinary function next to the agent, and call that.")
            return nil
        }
        // A tool and an agent take one value. An ordinary function can take several, saved as a list.
        let inputs = call.arguments.map { expression($0.expression, &steps) }
        let input = inputs.isEmpty ? ".literal(.null)" : inputs.count == 1 ? inputs[0] : ".list([\(inputs.joined(separator: ", "))])"
        return ".call(Swarm.__callee(\(name), \"\(name)\", \(file(raw)), line: \(at)), \(input), save: \(save), line: \(at))"
    }

    /// The name a closure gives its input, and its steps.
    private func nested(_ closure: ClosureExprSyntax) -> (String, [String]) {
        var parameter = "$0"
        if case .simpleInput(let names)? = closure.signature?.parameterClause, let first = names.first {
            parameter = first.name.text
        } else if case .parameterClause(let clause)? = closure.signature?.parameterClause, let first = clause.parameters.first {
            parameter = (first.secondName ?? first.firstName).text
        }
        let outer = scope
        scope.insert(parameter)
        defer { scope = outer }
        return (parameter, body(closure.statements))
    }

    // MARK: Expressions

    private func reference(_ name: String) -> String {
        scope.contains(name) ? ".local(\"\(name)\")" : "Swarm.__constant(\(name))"
    }

    private func expression(_ raw: ExprSyntax, _ steps: inout [String]) -> String {
        let value = strip(raw)
        if let reference = value.as(DeclReferenceExprSyntax.self) { return self.reference(reference.baseName.text) }
        if let member = value.as(MemberAccessExprSyntax.self) { return field(member, &steps) }
        if let chain = value.as(OptionalChainingExprSyntax.self) { return expression(chain.expression, &steps) }
        if let literal = literal(value, &steps) { return literal }
        if let tuple = value.as(TupleExprSyntax.self), tuple.elements.count == 1, let only = tuple.elements.first {
            return expression(only.expression, &steps)
        }
        if let array = value.as(ArrayExprSyntax.self) {
            return ".list([\(array.elements.map { expression($0.expression, &steps) }.joined(separator: ", "))])"
        }
        if let item = value.as(SubscriptCallExprSyntax.self), item.arguments.count == 1, let index = item.arguments.first {
            return ".item(\(expression(item.calledExpression, &steps)), \(expression(index.expression, &steps)))"
        }
        if let prefix = value.as(PrefixOperatorExprSyntax.self) {
            if prefix.operator.text == "!" { return ".not(\(expression(prefix.expression, &steps)))" }
            if prefix.operator.text == "-" { return ".math(.minus, .literal(.int(0)), \(expression(prefix.expression, &steps)))" }
        }
        if let ternary = value.as(TernaryExprSyntax.self) {
            let test = expression(ternary.condition, &steps)
            return ordered("Use `if` for this, because only one side should run.") {
                ".pick(\(test), \(expression(ternary.thenExpression, &steps)), \(expression(ternary.elseExpression, &steps)))"
            }
        }
        if let infix = value.as(InfixOperatorExprSyntax.self) { return combine(infix, &steps) }
        if let call = value.as(FunctionCallExprSyntax.self) { return self.call(call, &steps) }
        if value.is(ForceUnwrapExprSyntax.self) {
            fail(value, "unwrap", "Use `if let`, `guard let` or `?? fallback` instead of `!`, so the agent has a step for the empty case.")
        } else if value.is(ClosureExprSyntax.self) {
            fail(value, "closure", "A closure can't be saved as a step. Move this work into an ordinary function next to the agent, and call that.")
        } else {
            fail(value, "expression", "`\(value.trimmedDescription)` can't be saved as a step. Move it into an ordinary function next to the agent, and call that.")
        }
        return ".literal(.null)"
    }

    private func ordered(_ why: String, _ body: () -> String) -> String {
        let before = fixedOrder
        fixedOrder = why
        defer { fixedOrder = before }
        return body()
    }

    private func field(_ member: MemberAccessExprSyntax, _ steps: inout [String]) -> String {
        let name = member.declName.baseName.text
        guard let base = member.base else { return ".literal(.string(\"\(name)\"))" } // `.bill`, a case of an enum
        if let root = root(ExprSyntax(member)), !scope.contains(root) { return "Swarm.__constant(\(member.trimmedDescription))" }
        return ".field(\(expression(base, &steps)), \"\(name)\")"
    }

    private func literal(_ value: ExprSyntax, _ steps: inout [String]) -> String? {
        if value.is(IntegerLiteralExprSyntax.self) { return ".literal(.int(\(value.trimmedDescription)))" }
        if value.is(FloatLiteralExprSyntax.self) { return ".literal(.number(\(value.trimmedDescription)))" }
        if value.is(BooleanLiteralExprSyntax.self) { return ".literal(.bool(\(value.trimmedDescription)))" }
        if value.is(NilLiteralExprSyntax.self) { return ".literal(.null)" }
        guard let string = value.as(StringLiteralExprSyntax.self) else { return nil }
        let pounds = string.openingPounds?.text ?? ""
        var parts: [String] = []
        for segment in string.segments {
            switch segment {
            case .stringSegment(let text):
                // `content` keeps escapes as written. Only real quotes and line ends need new ones.
                let content = text.content.text
                    .split(separator: "\"", omittingEmptySubsequences: false).enumerated()
                    .reduce(into: "") { result, piece in
                        if piece.offset > 0 { result += result.hasSuffix("\\") && pounds.isEmpty ? "\"" : "\\\(pounds)\"" }
                        result += piece.element
                    }
                    .split(separator: "\n", omittingEmptySubsequences: false).joined(separator: "\\\(pounds)n")
                if !content.isEmpty { parts.append(".literal(.string(\(pounds)\"\(content)\"\(pounds)))") }
            case .expressionSegment(let inserted):
                guard inserted.expressions.count == 1, let only = inserted.expressions.first, only.label == nil else {
                    fail(inserted, "format", "Formatting can't run in a step. Format the value in an ordinary function next to the agent, and call that.")
                    return ".literal(.null)"
                }
                parts.append(expression(only.expression, &steps))
            }
        }
        if parts.isEmpty { return ".literal(.string(\"\"))" }
        if parts.count == 1, case .stringSegment? = string.segments.first(where: { !$0.trimmedDescription.isEmpty }) { return parts[0] }
        return ".join([\(parts.joined(separator: ", "))])"
    }

    private func combine(_ infix: InfixOperatorExprSyntax, _ steps: inout [String]) -> String {
        guard let op = infix.operator.as(BinaryOperatorExprSyntax.self)?.operator.text else {
            fail(infix, "operator", "`\(infix.operator.trimmedDescription)` can't be used in a step. Move this into an ordinary function next to the agent, and call that.")
            return ".literal(.null)"
        }
        let left = expression(infix.leftOperand, &steps)
        func right() -> String { expression(infix.rightOperand, &steps) }
        func lazily() -> String {
            ordered("Move this call into its own `let` first, because `\(op)` may skip it.") { right() }
        }
        switch op {
        case "==": return ".equal(\(left), \(right()))"
        case "!=": return ".not(.equal(\(left), \(right())))"
        case "<": return ".less(\(left), \(right()))"
        case ">": return ".less(\(right()), \(left))"
        case "<=": return ".not(.less(\(right()), \(left)))"
        case ">=": return ".not(.less(\(left), \(right())))"
        case "&&": return ".both(\(left), \(lazily()))"
        case "||": return ".not(.both(.not(\(left)), .not(\(lazily()))))"
        case "??": return ".either(\(left), \(lazily()))"
        case "+": return ".math(.plus, \(left), \(right()))"
        case "-": return ".math(.minus, \(left), \(right()))"
        case "*": return ".math(.times, \(left), \(right()))"
        default:
            fail(infix.operator, "operator", "`\(op)` can't be used in a step. Do this calculation in an ordinary function next to the agent, and call that.")
            return ".literal(.null)"
        }
    }

    private func call(_ call: FunctionCallExprSyntax, _ steps: inout [String]) -> String {
        if let type = typeName(call.calledExpression) { return create(type, call, &steps) }
        if let member = call.calledExpression.as(MemberAccessExprSyntax.self), member.base == nil {
            fail(call, "case-values", "An enum case with values can't be saved in a step. Use a `@Generable` struct.")
            return ".literal(.null)"
        }
        guard let root = root(call.calledExpression), !scope.contains(root) else {
            fail(call, "method", "Methods can't run in a step, because the step is saved as data. Move `\(call.trimmedDescription)` into an ordinary function next to the agent, and call that.")
            return ".literal(.null)"
        }
        if let fixedOrder {
            fail(call, "order", fixedOrder)
            return ".literal(.null)"
        }
        temporaries += 1
        let name = "_\(temporaries)"
        guard let effect = effect(ExprSyntax(call), save: "\"\(name)\"", &steps) else {
            if !failed { fail(call, "call", "`\(call.trimmedDescription)` can't be saved as a step. Move it into an ordinary function next to the agent, and call that.") }
            return ".literal(.null)"
        }
        steps.append(effect)
        return ".local(\"\(name)\")"
    }

    /// `NewEvent(title: …)`, written as a record with the same field names.
    private func create(_ type: String, _ call: FunctionCallExprSyntax, _ steps: inout [String]) -> String {
        let arguments = Array(call.arguments)
        if type == "String", arguments.count == 1, arguments[0].label == nil {
            return ".join([\(expression(arguments[0].expression, &steps))])"
        }
        guard call.trailingClosure == nil, arguments.allSatisfy({ $0.label != nil }), !["Int", "Double", "Bool", "Date", "Array"].contains(type) else {
            // A constant such as `Money(5)` works if nothing in it comes from the run.
            if arguments.allSatisfy({ $0.expression.is(IntegerLiteralExprSyntax.self) || $0.expression.is(StringLiteralExprSyntax.self) || $0.expression.is(FloatLiteralExprSyntax.self) }), type != "Date" {
                return "Swarm.__constant(\(call.trimmedDescription))"
            }
            fail(call, "conversion", "`\(call.trimmedDescription)` can't be saved as a step. Steps can create `@Generable` structs with labelled fields. Do conversions in an ordinary function next to the agent, and call that.")
            return ".literal(.null)"
        }
        let fields = arguments.map { "(\"\($0.label!.text)\", \(expression($0.expression, &steps)))" }
        return ".record(Swarm.__shape(\(type).self), [\(fields.joined(separator: ", "))])"
    }
}
