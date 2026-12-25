import SwiftCompilerPlugin
import SwiftSyntaxMacros

@main
struct SwarmMacrosPlugin: CompilerPlugin {
    let providingMacros: [Macro.Type] = [
        ToolMacro.self,
        ParameterMacro.self,
        AgentMacro.self,
        PromptMacro.self,
        BuilderMacro.self,
        InlineToolMacro.self,
        IntentToolMacro.self,
        AgentIntentMacro.self,
    ]
}
