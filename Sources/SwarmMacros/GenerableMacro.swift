import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

/// Describes a struct or an enum to models, and gives a public struct a public initializer.
public struct GenerableMacro: ExtensionMacro, MemberMacro {
    private struct Field {
        let name: String
        let type: String
        let about: String
        let initial: String?
    }

    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        let name = type.trimmedDescription
        let about = literal(comment(declaration.leadingTrivia))
        let shape: String
        if let choice = declaration.as(EnumDeclSyntax.self) {
            guard let cases = cases(of: choice, in: context) else { return [] }
            shape = ".choice(\"\(name)\", [\(cases.map { "\"\($0)\"" }.joined(separator: ", "))])"
        } else if declaration.is(StructDeclSyntax.self) {
            let fields = fields(of: declaration, in: context)
            if let itself = fields.first(where: { $0.type.split(whereSeparator: { "[]?: ".contains($0) }).contains { $0 == name } }) {
                context.fail(declaration, "recursive", "`\(itself.name)` holds another \(name), which a model can't be asked for. Use a list of ids instead.")
                return []
            }
            let all = fields.map { ".init(\"\($0.name)\", \(literal($0.about)), Swarm.__shape(\($0.type).self))" }
            shape = ".record(\"\(name)\", about: \(about), [\(all.joined(separator: ", "))])"
        } else {
            context.fail(node, "generable-kind", "@Generable works on a struct, or on an enum of plain cases.")
            return []
        }
        let access = access(declaration)
        return [try ExtensionDeclSyntax("extension \(type.trimmed): Swarm.Generable { \(raw: access)static var shape: Swarm.Shape { \(raw: shape) } }")]
    }

    public static func expansion(
        of node: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        // Swift writes this initializer itself, but only for use inside the same module.
        guard declaration.is(StructDeclSyntax.self), !access(declaration).isEmpty,
              !declaration.memberBlock.members.contains(where: { $0.decl.is(InitializerDeclSyntax.self) }) else { return [] }
        let fields = fields(of: declaration, in: nil)
        let parameters = fields.map { field in
            let initial = field.initial ?? (field.type.hasSuffix("?") ? "nil" : nil)
            return "\(field.name): \(field.type)" + (initial.map { " = \($0)" } ?? "")
        }
        let body = fields.map { "self.\($0.name) = \($0.name)" }.joined(separator: "\n")
        return ["\(raw: access(declaration))init(\(raw: parameters.joined(separator: ", "))) {\n\(raw: body)\n}"]
    }

    private static func access(_ declaration: some DeclGroupSyntax) -> String {
        declaration.modifiers.contains { $0.name.text == "public" } ? "public " :
            declaration.modifiers.contains { $0.name.text == "package" } ? "package " : ""
    }

    private static func fields(of declaration: some DeclGroupSyntax, in context: (any MacroExpansionContext)?) -> [Field] {
        declaration.memberBlock.members.compactMap { $0.decl.as(VariableDeclSyntax.self) }.flatMap { variable -> [Field] in
            guard !variable.modifiers.contains(where: { ["static", "lazy"].contains($0.name.text) }) else { return [] }
            let shared = variable.bindings.last?.typeAnnotation?.type.trimmedDescription
            return variable.bindings.compactMap { binding -> Field? in
                if let accessors = binding.accessorBlock {
                    guard case .accessors(let list) = accessors.accessors,
                          list.allSatisfy({ ["willSet", "didSet"].contains($0.accessorSpecifier.text) }) else { return nil }
                }
                guard let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text else { return nil }
                guard let type = binding.typeAnnotation?.type.trimmedDescription ?? shared else {
                    context?.fail(binding, "field-type", "Write this field's type: `var \(name): String`.")
                    return nil
                }
                if variable.bindingSpecifier.text == "let", binding.initializer != nil {
                    context?.fail(binding, "fixed-field", "A field with a fixed value can't be filled in. Use `var`, or make it `static`.")
                    return nil
                }
                return Field(name: name, type: type, about: comment(variable.leadingTrivia), initial: binding.initializer?.value.trimmedDescription)
            }
        }
    }

    private static func cases(of choice: EnumDeclSyntax, in context: some MacroExpansionContext) -> [String]? {
        guard choice.inheritanceClause?.inheritedTypes.contains(where: { $0.type.trimmedDescription == "String" }) == true else {
            context.fail(choice.name, "enum-string", "Write `enum \(choice.name.text): String`, so each case is saved by its name.")
            return nil
        }
        let elements = choice.memberBlock.members.compactMap { $0.decl.as(EnumCaseDeclSyntax.self) }.flatMap(\.elements)
        if let custom = elements.first(where: { $0.rawValue != nil }) {
            context.fail(custom, "enum-raw", "Leave out the raw value. Swarm saves each case by its name.")
            return nil
        }
        return elements.map(\.name.text)
    }

    /// The `///` comment above a declaration, which becomes its description for the model.
    private static func comment(_ trivia: Trivia) -> String {
        trivia.compactMap { piece -> String? in
            guard case .docLineComment(let line) = piece else { return nil }
            return String(line.dropFirst(3).drop { $0 == " " })
        }.joined(separator: " ")
    }

    private static func literal(_ text: String) -> String {
        StringLiteralExprSyntax(content: text).description
    }
}
