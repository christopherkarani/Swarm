import SwiftCompilerPlugin
import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxMacros

@main
struct SwarmPlugin: CompilerPlugin {
    let providingMacros: [Macro.Type] = [AgentMacro.self, GenerableMacro.self]
}

/// One compile error: what is wrong, and what to write instead.
struct Mistake: DiagnosticMessage {
    let id: String
    let message: String
    var diagnosticID: MessageID { MessageID(domain: "Swarm", id: id) }
    var severity: DiagnosticSeverity { .error }
}

extension MacroExpansionContext {
    func fail(_ node: some SyntaxProtocol, _ id: String, _ message: String) {
        diagnose(Diagnostic(node: Syntax(node), message: Mistake(id: id, message: message)))
    }
}
