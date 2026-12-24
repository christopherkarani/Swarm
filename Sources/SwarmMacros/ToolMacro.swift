// ToolMacro.swift
// SwarmMacros
//
// Implementation of the @Tool macro for generating Tool protocol conformance.

import Foundation
import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

// MARK: - ToolMacro

/// The `@Tool` macro generates Tool protocol conformance for a struct.
///
/// Usage:
/// ```swift
/// @Tool("Calculates mathematical expressions")
/// struct CalculatorTool {
///     @Parameter("The expression to evaluate")
///     var expression: String
///
///     func execute() async throws -> Double {
///         // Implementation
///     }
/// }
/// ```
///
/// Generates:
/// - `name` property (from the `name:` argument, or derived from the type name)
/// - `description` property (from the macro argument)
/// - `parameters` array (from `@Parameter` properties)
/// - `Input` / `Output` and typed `execute(_:)`
/// - `Tool` and `Sendable` conformances
///
/// Parameter types are mapped from Swift (`String`, `Int`, `Double`/`Float`,
/// `Bool`, arrays of those, and `Optional` thereof). Unsupported types —
/// including dictionaries — are compile errors. Use `@Parameter(oneOf:)` for
/// string enums, or `FunctionTool` for objects, dictionaries, and `.any`.
public struct ToolMacro: MemberMacro, ExtensionMacro {

    // MARK: - MemberMacro

    public static func expansion(
        of node: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        // Extract the description from macro argument
        guard let description = extractDescription(from: node) else {
            throw MacroError.missingDescription
        }

        // Get the type name
        guard let structDecl = declaration.as(StructDeclSyntax.self) else {
            throw MacroError.onlyApplicableToStruct
        }
        let typeName = structDecl.name.text

        let toolName = try toolName(from: node, typeName: typeName)

        // Find all @Parameter annotated properties
        let (parameters, diagnostics) = extractParameters(from: declaration)
        if !diagnostics.isEmpty {
            throw DiagnosticsError(diagnostics: diagnostics)
        }

        // Generate members
        var members: [DeclSyntax] = []

        // 1. Generate name property
        members.append("""
            public let name: String = "\(raw: toolName)"
            """)

        // 2. Generate description property
        members.append("""
            public let description: String = \(literal: description)
            """)

        // 3. Generate parameters array
        let parametersArray = generateParametersArray(parameters)
        members.append("""
            public let parameters: [ToolParameter] = \(raw: parametersArray)
            """)

        // 4. Generate init if not present
        if !hasInit(in: declaration) {
            members.append(generateInit(for: structDecl, parameters: parameters))
        }

        // 5. Generate Tool protocol members: Input struct, Output typealias, typed execute
        let userReturnType = extractUserExecuteReturnType(from: declaration)
        let inputStruct = generateInputStruct(parameters: parameters)
        members.append(inputStruct)
        members.append("""
            public typealias Output = \(raw: userReturnType)
            """)
        let typedExecute = generateTypedExecute(parameters: parameters, returnType: userReturnType)
        members.append(typedExecute)

        return members
    }

    // MARK: - ExtensionMacro

    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        // Only add extension for valid Tool declarations
        // Must be a struct with a description argument and mappable parameters
        guard declaration.is(StructDeclSyntax.self),
              extractDescription(from: node) != nil else {
            return []
        }
        // The member expansion reports a bad name.
        guard (try? toolName(from: node, typeName: type.trimmedDescription)) != nil else {
            return []
        }
        let (_, diagnostics) = extractParameters(from: declaration)
        guard diagnostics.isEmpty else {
            return []
        }
        // Add Tool and Sendable conformance (AnyJSONTool bridging is handled by AnyJSONToolAdapter).
        // `SwarmTool` rather than `Tool`, which is ambiguous when the file also
        // imports FoundationModels.
        let toolExtension = try ExtensionDeclSyntax("extension \(type): SwarmTool, Sendable {}")
        return [toolExtension]
    }

    // MARK: - Helper Methods

    /// Extracts the description string from the macro attribute.
    private static func extractDescription(from node: AttributeSyntax) -> String? {
        guard let arguments = node.arguments?.as(LabeledExprListSyntax.self),
              let firstArg = arguments.first,
              let stringLiteral = firstArg.expression.as(StringLiteralExprSyntax.self) else {
            return nil
        }
        return extractStaticStringLiteral(from: stringLiteral)
    }

    /// The `name:` argument, or else a name derived from the type.
    ///
    /// Model providers reject other characters, so a bad name fails here
    /// instead of in the first request.
    private static func toolName(from node: AttributeSyntax, typeName: String) throws -> String {
        guard let argument = node.arguments?.as(LabeledExprListSyntax.self)?
            .first(where: { $0.label?.text == "name" }),
            !argument.expression.is(NilLiteralExprSyntax.self)
        else { return deriveToolName(from: typeName) }
        guard let literal = argument.expression.as(StringLiteralExprSyntax.self),
              let name = extractStaticStringLiteral(from: literal)
        else { throw MacroError.nameNotALiteral }
        let isValid = (1 ... 64).contains(name.count) && name.allSatisfy { character in
            character.isASCII && (character.isLetter || character.isNumber || character == "_" || character == "-")
        }
        guard isValid else { throw MacroError.invalidName(name) }
        return name
    }

    /// Derives the tool name from the type name.
    private static func deriveToolName(from typeName: String) -> String {
        var name = typeName
        // Remove "Tool" suffix if present
        if name.hasSuffix("Tool") {
            name = String(name.dropLast(4))
        }
        // A run of capitals is one word: `SearchFAQ` is `search_faq` and
        // `HTTPGet` is `http_get`.
        let characters = Array(name)
        var output = ""
        for (index, character) in characters.enumerated() {
            if character.isUppercase, index > 0 {
                let previous = characters[index - 1]
                let nextIsLowercase = index + 1 < characters.count && characters[index + 1].isLowercase
                if previous.isLowercase || previous.isNumber || (previous.isUppercase && nextIsLowercase) {
                    output.append("_")
                }
            }
            output.append(character.lowercased())
        }
        return output
    }

    /// Extracts @Parameter annotated properties from the declaration.
    private static func extractParameters(
        from declaration: some DeclGroupSyntax
    ) -> (parameters: [ParameterInfo], diagnostics: [Diagnostic]) {
        var parameters: [ParameterInfo] = []
        var diagnostics: [Diagnostic] = []

        for member in declaration.memberBlock.members {
            guard let varDecl = member.decl.as(VariableDeclSyntax.self) else { continue }

            // Check for @Parameter attribute
            let parameterAttr = varDecl.attributes.first { attr in
                guard let attr = attr.as(AttributeSyntax.self),
                      let identifier = attr.attributeName.as(IdentifierTypeSyntax.self) else {
                    return false
                }
                return identifier.name.text == "Parameter"
            }

            guard let attr = parameterAttr?.as(AttributeSyntax.self) else { continue }

            // Extract parameter info
            for binding in varDecl.bindings {
                guard let pattern = binding.pattern.as(IdentifierPatternSyntax.self) else { continue }
                let propertyName = pattern.identifier.text

                guard let typeSyntax = binding.typeAnnotation?.type else {
                    diagnostics.append(
                        ToolParameterTypeDiagnostic.missingTypeAnnotation(propertyName)
                            .diagnostic(at: pattern)
                    )
                    continue
                }
                let swiftType = typeSyntax.description.trimmingCharacters(in: .whitespaces)

                let paramDescription = extractParameterDescription(from: attr)
                let paramDefault = extractParameterDefault(from: attr)
                let oneOfOptions = extractOneOfOptions(from: attr)
                let defaultExpression = paramDefault ?? binding.initializer?.value
                let defaultValue = defaultExpression?.description

                switch ParameterTypeMapping.map(typeSyntax, oneOf: oneOfOptions) {
                case let .mapped(mapped):
                    var sendableDefault: String?
                    if let defaultExpression {
                        switch ParameterTypeMapping.convertDefault(defaultExpression, type: typeSyntax) {
                        case let .mapped(encoded):
                            sendableDefault = encoded
                        case let .diagnostic(diagnostic):
                            diagnostics.append(diagnostic)
                            continue
                        }
                    }

                    parameters.append(ParameterInfo(
                        name: propertyName,
                        description: paramDescription ?? "Parameter \(propertyName)",
                        swiftType: swiftType,
                        isOptional: mapped.isTypeOptional || defaultValue != nil,
                        typeIsOptional: mapped.isTypeOptional,
                        defaultValue: defaultValue,
                        hasPropertyInitializer: binding.initializer != nil,
                        sendableDefaultLiteral: sendableDefault,
                        schemaLiteral: mapped.schemaLiteral
                    ))

                case let .diagnostic(diagnostic):
                    diagnostics.append(diagnostic)
                }
            }
        }

        return (parameters, diagnostics)
    }

    /// Extracts description from @Parameter attribute.
    private static func extractParameterDescription(from attr: AttributeSyntax) -> String? {
        guard let arguments = attr.arguments?.as(LabeledExprListSyntax.self) else { return nil }

        // First unlabeled argument is the description
        for arg in arguments {
            if arg.label == nil,
               let stringLiteral = arg.expression.as(StringLiteralExprSyntax.self) {
                return extractStaticStringLiteral(from: stringLiteral)
            }
        }
        return nil
    }

    /// Extracts default value from @Parameter attribute.
    private static func extractParameterDefault(from attr: AttributeSyntax) -> ExprSyntax? {
        guard let arguments = attr.arguments?.as(LabeledExprListSyntax.self) else { return nil }

        for arg in arguments where arg.label?.text == "default" {
            return arg.expression
        }
        return nil
    }

    /// Extracts oneOf options from @Parameter attribute.
    private static func extractOneOfOptions(from attr: AttributeSyntax) -> [String]? {
        guard let arguments = attr.arguments?.as(LabeledExprListSyntax.self) else { return nil }

        for arg in arguments {
            if arg.label?.text == "oneOf",
               let arrayExpr = arg.expression.as(ArrayExprSyntax.self) {
                var options: [String] = []
                for element in arrayExpr.elements {
                    if let stringLiteral = element.expression.as(StringLiteralExprSyntax.self),
                       let option = extractStaticStringLiteral(from: stringLiteral) {
                        options.append(option)
                    }
                }
                return options
            }
        }
        return nil
    }

    /// Checks if the declaration already has an init.
    private static func hasInit(in declaration: some DeclGroupSyntax) -> Bool {
        for member in declaration.memberBlock.members where member.decl.is(InitializerDeclSyntax.self) {
            return true
        }
        return false
    }

    /// Generates the tool's initializer.
    ///
    /// Two kinds of stored property have no value yet and must be set here:
    /// - Required `@Parameter` properties get a placeholder. `execute(_:)`
    ///   overwrites every parameter from the decoded arguments before the
    ///   user's `execute()` runs, so the placeholder is never observed.
    /// - Dependencies (stored properties without `@Parameter` or a default,
    ///   such as `let store: NoteStore`) become initializer arguments.
    private static func generateInit(
        for declaration: StructDeclSyntax,
        parameters: [ParameterInfo]
    ) -> DeclSyntax {
        let dependencies = extractDependencies(from: declaration)
        let placeholders = parameters
            .filter { !$0.hasPropertyInitializer && !$0.swiftType.hasSuffix("?") }
            .map { param in
                let value = param.defaultValue
                    ?? (param.typeIsOptional ? "nil" : placeholderValue(for: param.swiftType))
                return "self.\(param.name) = \(value)"
            }

        guard !dependencies.isEmpty || !placeholders.isEmpty else {
            return "public init() {}"
        }

        // A public initializer can't mention a non-public type, so only claim
        // `public` when every dependency is itself declared public.
        let isPublic = dependencies.allSatisfy(\.isPublic)
        let arguments = dependencies.map(\.initializerArgument).joined(separator: ", ")
        let assignments = (dependencies.map { "self.\($0.name) = \($0.name)" } + placeholders)
            .joined(separator: "\n    ")
        return """
            \(raw: isPublic ? "public " : "")init(\(raw: arguments)) {
                \(raw: assignments)
            }
            """
    }

    /// A stored property the caller must supply when creating the tool.
    private struct Dependency {
        let name: String
        let type: TypeSyntax
        let isPublic: Bool

        var initializerArgument: String {
            let isFunction = type.is(FunctionTypeSyntax.self)
                || type.as(AttributedTypeSyntax.self)?.baseType.is(FunctionTypeSyntax.self) == true
            return "\(name): \(isFunction ? "@escaping " : "")\(type.trimmedDescription)"
        }
    }

    /// Finds stored properties that have neither `@Parameter` nor a value.
    private static func extractDependencies(from declaration: StructDeclSyntax) -> [Dependency] {
        declaration.memberBlock.members.flatMap { member -> [Dependency] in
            guard let varDecl = member.decl.as(VariableDeclSyntax.self),
                  varDecl.attributes.isEmpty,
                  !varDecl.modifiers.contains(where: { ["static", "lazy"].contains($0.name.text) })
            else {
                return []
            }
            let isLet = varDecl.bindingSpecifier.tokenKind == .keyword(.let)
            let isPublic = varDecl.modifiers.contains { $0.name.text == "public" }

            // `let a, b: T` annotates only the last binding, so carry it back.
            var trailingType: TypeSyntax?
            return varDecl.bindings.reversed().compactMap { binding -> Dependency? in
                trailingType = binding.typeAnnotation?.type ?? trailingType
                guard let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text,
                      let type = trailingType,
                      binding.initializer == nil,
                      isStored(binding),
                      isLet || !isOptional(type)
                else {
                    return nil
                }
                return Dependency(name: name, type: type, isPublic: isPublic)
            }.reversed()
        }
    }

    /// Whether the binding has storage: no accessors, or only observers.
    private static func isStored(_ binding: PatternBindingSyntax) -> Bool {
        guard let accessorBlock = binding.accessorBlock else { return true }
        guard case let .accessors(accessors) = accessorBlock.accessors else { return false }
        return accessors.allSatisfy { ["willSet", "didSet"].contains($0.accessorSpecifier.text) }
    }

    private static func isOptional(_ type: TypeSyntax) -> Bool {
        type.is(OptionalTypeSyntax.self)
            || type.is(ImplicitlyUnwrappedOptionalTypeSyntax.self)
            || type.as(IdentifierTypeSyntax.self)?.name.text == "Optional"
    }

    /// A value of `swiftType` for a required parameter that hasn't been decoded yet.
    ///
    /// Covers exactly the types `ParameterTypeMapping` accepts; anything else is
    /// already a compile error.
    private static func placeholderValue(for swiftType: String) -> String {
        if swiftType.hasPrefix("[") || swiftType.hasPrefix("Array<") || swiftType.hasPrefix("Swift.Array<") {
            return "[]"
        }
        switch swiftType.replacingOccurrences(of: "Swift.", with: "") {
        case "String": return "\"\""
        case "Bool": return "false"
        default: return "0"
        }
    }

    /// Generates the parameters array code.
    private static func generateParametersArray(_ parameters: [ParameterInfo]) -> String {
        if parameters.isEmpty {
            return "[]"
        }

        let parameterStrings = parameters.map { param -> String in
            let isRequired = !param.isOptional

            var defaultValueStr = ""
            if let sendableDefault = param.sendableDefaultLiteral {
                defaultValueStr = ", defaultValue: \(sendableDefault)"
            }

            return """
                ToolParameter(
                    name: \(stringLiteral(param.name)),
                    description: \(stringLiteral(param.description)),
                    type: \(param.schemaLiteral),
                    isRequired: \(isRequired)\(defaultValueStr)
                )
            """
        }

        return "[\n        " + parameterStrings.joined(separator: ",\n        ") + "\n    ]"
    }

    private static func stringLiteral(_ value: String) -> String {
        String(reflecting: value)
    }

    private static func extractStaticStringLiteral(from stringLiteral: StringLiteralExprSyntax) -> String? {
        let rawDelimiterCount = stringLiteral.openingQuote.text.prefix { $0 == "#" }.count
        var value = ""

        for segment in stringLiteral.segments {
            guard let stringSegment = segment.as(StringSegmentSyntax.self) else {
                return nil
            }
            value += decodeStringLiteralSegment(stringSegment.content.text, rawDelimiterCount: rawDelimiterCount)
        }

        return value
    }

    private static func decodeStringLiteralSegment(_ text: String, rawDelimiterCount: Int) -> String {
        var decoded = ""
        var index = text.startIndex

        while index < text.endIndex {
            let character = text[index]
            guard character == "\\" else {
                decoded.append(character)
                index = text.index(after: index)
                continue
            }

            index = text.index(after: index)
            var hashCount = 0
            var scanIndex = index
            while scanIndex < text.endIndex, text[scanIndex] == "#" {
                hashCount += 1
                scanIndex = text.index(after: scanIndex)
            }

            guard hashCount == rawDelimiterCount, scanIndex < text.endIndex else {
                decoded.append("\\")
                continue
            }

            index = scanIndex
            let escaped = text[index]
            switch escaped {
            case "\"":
                decoded.append("\"")
            case "\\":
                decoded.append("\\")
            case "0":
                decoded.append("\0")
            case "n":
                decoded.append("\n")
            case "r":
                decoded.append("\r")
            case "t":
                decoded.append("\t")
            case "u":
                if decodeUnicodeEscape(from: text, index: &index, into: &decoded) {
                    continue
                }
                decoded += rawEscape(escaped, rawDelimiterCount: rawDelimiterCount)
            default:
                decoded += rawEscape(escaped, rawDelimiterCount: rawDelimiterCount)
            }
            index = text.index(after: index)
        }

        return decoded
    }

    private static func decodeUnicodeEscape(
        from text: String,
        index: inout String.Index,
        into decoded: inout String
    ) -> Bool {
        var scanIndex = text.index(after: index)
        guard scanIndex < text.endIndex, text[scanIndex] == "{" else {
            return false
        }

        scanIndex = text.index(after: scanIndex)
        var hex = ""
        while scanIndex < text.endIndex, text[scanIndex] != "}" {
            hex.append(text[scanIndex])
            scanIndex = text.index(after: scanIndex)
        }

        guard scanIndex < text.endIndex,
              let scalarValue = UInt32(hex, radix: 16),
              let scalar = UnicodeScalar(scalarValue) else {
            return false
        }

        decoded.append(Character(scalar))
        index = text.index(after: scanIndex)
        return true
    }

    private static func rawEscape(_ escaped: Character, rawDelimiterCount: Int) -> String {
        "\\" + String(repeating: "#", count: rawDelimiterCount) + String(escaped)
    }

    // MARK: - Tool Protocol Member Generation

    /// Extracts the return type of the user's execute() method.
    private static func extractUserExecuteReturnType(from declaration: some DeclGroupSyntax) -> String {
        for member in declaration.memberBlock.members {
            if let funcDecl = member.decl.as(FunctionDeclSyntax.self),
               funcDecl.name.text == "execute",
               funcDecl.signature.parameterClause.parameters.isEmpty {
                if let returnClause = funcDecl.signature.returnClause {
                    return returnClause.type.description.trimmingCharacters(in: .whitespaces)
                }
                return "Void"
            }
        }
        return "Void"
    }

    /// Generates the nested `Input` struct conforming to `Codable & Sendable`.
    private static func generateInputStruct(parameters: [ParameterInfo]) -> DeclSyntax {
        if parameters.isEmpty {
            return """
                public struct Input: Codable, Sendable {
                }
                """
        }

        let properties = parameters.map { param -> String in
            let swiftType: String
            if param.isOptional && !param.typeIsOptional {
                swiftType = param.swiftType + "?"
            } else {
                swiftType = param.swiftType
            }
            if let defaultValue = param.defaultValue {
                return "    public var \(param.name): \(swiftType) = \(defaultValue)"
            } else {
                return "    public var \(param.name): \(swiftType)"
            }
        }.joined(separator: "\n")

        return """
            public struct Input: Codable, Sendable {
            \(raw: properties)
            }
            """
    }

    /// Generates the typed `execute(_ input: Input) async throws -> Output` method.
    private static func generateTypedExecute(parameters: [ParameterInfo], returnType: String) -> DeclSyntax {
        if parameters.isEmpty {
            let conversion = generateTypedReturnConversion(returnType)
            return """
                public func execute(_ input: Input) async throws -> Output {
                    var toolCopy = self
                    \(raw: conversion)
                }
                """
        }

        // For optional params (those with defaults), the Input property is Optional<T>.
        // When assigning back to a non-optional property, use nil-coalescing with the default value.
        let assignments = parameters.map { param -> String in
            // Input property is optional when the schema parameter is optional
            // but the stored Swift type is not already Optional.
            let inputIsOptional = param.isOptional && !param.typeIsOptional
            if inputIsOptional, let defaultValue = param.defaultValue {
                return "toolCopy.\(param.name) = input.\(param.name) ?? \(defaultValue)"
            } else {
                return "toolCopy.\(param.name) = input.\(param.name)"
            }
        }.joined(separator: "\n        ")

        let conversion = generateTypedReturnConversion(returnType)

        return """
            public func execute(_ input: Input) async throws -> Output {
                var toolCopy = self
                \(raw: assignments)
                \(raw: conversion)
            }
            """
    }

    /// Generates the return statement for the typed execute method.
    /// For most types the user's execute() IS the Output, so we just return it directly.
    private static func generateTypedReturnConversion(_ returnType: String) -> String {
        let clean = returnType.trimmingCharacters(in: .whitespaces)
        if clean == "Void" || clean == "()" {
            return "try await toolCopy.execute()"
        }
        return "return try await toolCopy.execute()"
    }
}

// MARK: - ParameterInfo

/// Information about a tool parameter.
struct ParameterInfo {
    let name: String
    let description: String
    let swiftType: String
    let isOptional: Bool
    let typeIsOptional: Bool
    let defaultValue: String?
    /// Whether the property itself is declared with `= value`. A default given
    /// only as `@Parameter(default:)` doesn't initialize the property.
    let hasPropertyInitializer: Bool
    let sendableDefaultLiteral: String?
    let schemaLiteral: String
}

// MARK: - MacroError

/// Errors that can occur during macro expansion.
enum MacroError: Error, CustomStringConvertible {
    case missingDescription
    case onlyApplicableToStruct
    case nameNotALiteral
    case invalidName(String)

    var description: String {
        switch self {
        case .missingDescription:
            return "@Tool requires a description string argument"
        case .onlyApplicableToStruct:
            return "@Tool can only be applied to structs"
        case .nameNotALiteral:
            return "The name of a @Tool must be a string literal"
        case .invalidName(let name):
            return "\"\(name)\" is not a valid tool name. Use 1 to 64 ASCII letters, digits, \"_\" or \"-\""
        }
    }
}
