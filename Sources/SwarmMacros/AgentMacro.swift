import SwiftSyntax
import SwiftSyntaxMacros

/// Turns the body of `#Agent` into steps that can be saved, checked and resumed.
///
/// The compiler has already type-checked the closure as ordinary Swift by the time this runs, so
/// everything here is about which Swift can be saved as a step.
public struct AgentMacro: ExpressionMacro {
    public static func expansion(
        of node: some FreestandingMacroExpansionSyntax,
        in context: some MacroExpansionContext
    ) throws -> ExprSyntax {
        guard let closure = node.trailingClosure ?? node.arguments.last?.expression.as(ClosureExprSyntax.self) else {
            context.fail(node, "no-closure", "#Agent needs a body: #Agent(\"name\") { (input: Input) in … }")
            return "Swarm.__broken()"
        }
        let unlabelled = node.arguments.filter { !$0.expression.is(ClosureExprSyntax.self) }.map(\.expression)
        let name = unlabelled.first?.trimmedDescription ?? "\"agent\""
        let about = unlabelled.dropFirst().first?.trimmedDescription ?? "\"\""

        var input = "input"
        if case .parameterClause(let clause)? = closure.signature?.parameterClause, let first = clause.parameters.first {
            input = (first.secondName ?? first.firstName).text
        } else if case .simpleInput(let names)? = closure.signature?.parameterClause, let first = names.first {
            input = first.name.text
        }

        let compiler = StepCompiler(context: context, scope: [input])
        let steps = compiler.body(closure.statements)
        // One clear error is better than that error and a guess about the broken result.
        if compiler.failed { return "Swarm.__broken()" }

        let file = context.location(of: node, at: .afterLeadingTrivia, filePathMode: .fileID)?.file.trimmedDescription ?? "\"\""
        let source = "#####\"\"\"\n\(closure.statements.trimmedDescription)\n\"\"\"#####"
        return """
        Swarm.Agent(name: \(raw: name), about: \(raw: about), input: "\(raw: input)", file: \(raw: file), source: \(raw: source), steps: [
        \(raw: steps.joined(separator: ",\n"))
        ])
        """
    }
}
