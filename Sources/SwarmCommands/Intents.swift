import Foundation
import Swarm

/// Writes App Intents for agents, and notices when they no longer fit.
///
/// Apple reads an intent's title and parameters when the app is built, so they have to be ordinary code in the app.
enum Intents {
    private static let mark = "// agent: "
    private static func words(_ name: String) -> [String] { name.split { !$0.isLetter && !$0.isNumber }.map(String.init) }
    static func typeName(_ name: String) -> String { words(name).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined() }
    static func title(_ name: String) -> String {
        // "firstName" and "first_name" both become "First name".
        var text = ""
        for character in words(name).joined(separator: " ") {
            if character.isUppercase, text.last?.isLowercase == true { text += " " }
            text.append(character.lowercased())
        }
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    private static func variable(_ name: String) -> String {
        let type = typeName(name)
        return type.prefix(1).lowercased() + type.dropFirst()
    }

    static func literal(_ text: String) -> String { Value.string(text).json.replacingOccurrences(of: "\\/", with: "/") }

    /// Changes when what the agent takes or gives changes.
    private static func line(_ agent: Blueprint) -> String {
        "\(mark)\(agent.name) \(Fingerprint(of: [agent.takes, agent.gives]))"
    }

    private struct Parameter {
        var code: String
        /// How the agent gets it.
        var use: String
        /// Another type it needs.
        var type = ""
    }

    private static func parameter(_ name: String, _ about: String, _ shape: Shape, _ owner: String) -> Parameter? {
        var type: String, use = name, options = "", extra = ""
        switch shape {
        case .text: type = "String"
        case .integer: type = "Int"
        case .number: type = "Double"
        case .bool: type = "Bool"
        case .date: type = "Date"
        case .link: type = "URL"
        case .image:
            type = "IntentFile"
            options = ", supportedContentTypes: [.image]"
            use = "Image(\(name))"
        case .optional(let inner):
            guard var found = parameter(name, about, inner, owner), !found.code.hasSuffix("?") else { return nil }
            found.code += "?"
            if case .image = inner { found.use = "\(name).map { Image($0) }" }
            if case .choice(let type, _) = inner { found.use = "\(name).flatMap { \(type)(rawValue: $0.rawValue) }" }
            return found
        case .list(let item):
            guard [.text, .integer, .number, .date, .link].contains(item) else { return nil }
            type = "[\(item.name)]"
        case .choice(let name, let names):
            type = "\(owner)\(name)"
            use = "\(name)(rawValue: \(use).rawValue)!"
            extra = """

            enum \(type): String, AppEnum {
                case \(names.joined(separator: ", "))
                static let typeDisplayRepresentation: TypeDisplayRepresentation = \(literal(title(name)))
                static let caseDisplayRepresentations: [\(type): DisplayRepresentation] = [
            \(names.map { "        .\($0): \(literal(title($0)))," }.joined(separator: "\n"))
                ]
            }

            """
        case .nothing, .record: return nil
        }
        let description = about.isEmpty ? "" : ", description: \(literal(about))"
        return Parameter(code: "    @Parameter(title: \(literal(title(name)))\(description)\(options)) var \(name): \(type)", use: use, type: extra)
    }

    /// An agent that a Shortcut can't start is left out, with a comment that says why.
    static func write(_ agents: [Blueprint], world: String) throws -> String {
        var parts: [String] = [], modules: Set<String> = [], shortcuts: [String] = [], left: [String] = []
        func write(_ agent: Blueprint) throws {
            let type = typeName(agent.name) + "Intent", name = title(agent.name)
            var parameters: [Parameter] = [], input = ""
            func cannot(_ what: String) -> Failure {
                Failure(problem: "\(agent.name) takes \(what), and a Shortcut can't ask for that", fix: "Give it an agent that takes text, numbers, dates, links, a picture, or a record of those")
            }
            let isChat = agent.takes == Message.shape
            if isChat {
                parameters = [Parameter(code: "    @Parameter(title: \"Message\", description: \"What the person says\") var text: String", use: "text")]
                input = "Message(text)"
            } else if case .record(let record, _, let fields) = agent.takes {
                for field in fields {
                    guard let found = parameter(field.name, field.about, field.shape, typeName(agent.name)) else { throw cannot("`\(field.name)`: \(field.shape.name)") }
                    parameters.append(found)
                }
                input = "\(record)(\(zip(fields, parameters).map { "\($0.name): \($1.use)" }.joined(separator: ", ")))"
            } else if agent.takes != .nothing {
                guard let found = parameter(agent.input, "What it works on", agent.takes, typeName(agent.name)) else { throw cannot(agent.takes.name) }
                parameters = [found]
                input = found.use
            }
            let simple: Set<Shape> = [.text, .integer, .number, .bool, .date, .link]
            let gives = simple.contains(agent.gives) ? agent.gives.name : agent.gives == .nothing ? nil : "String"
            let value = simple.contains(agent.gives) ? "result" : "words(for: result)"
            let call = "try await runAgent(\(variable(agent.name))\(input.isEmpty ? "" : ", \(input)"), in: \(world))"
            let body = gives == nil ? """
                    \(call)
                    return .result(dialog: "Done")
            """ : """
                    let result = \(call)
                    return .result(value: \(value), dialog: "\\(words(for: result))")
            """
            modules.insert(agent.file.split(separator: "/").first.map(String.init) ?? "")
            parts.append(parameters.map(\.type).joined() + """

            \(line(agent))
            struct \(type): LongRunningIntent, CancellableIntent {
                static let title: LocalizedStringResource = \(literal(name))
                static let description = IntentDescription(\(literal(agent.about.isEmpty ? name : agent.about)))
                /// On a locked iPhone the person unlocks it first. An agent without private data can have `.alwaysAllowed`.
                static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

            \(parameters.map(\.code).joined(separator: "\n"))

                func perform() async throws -> some IntentResult & \(gives.map { "ReturnsValue<\($0)> & " } ?? "")ProvidesDialog {
            \(body)
                }
            }

            """.replacingOccurrences(of: "\n\n\n", with: "\n\n"))
            shortcuts.append("""
                    AppShortcut(
                        intent: \(type)(),
                        phrases: ["\(name) with \\(.applicationName)", "\(name) in \\(.applicationName)"],
                        shortTitle: \(literal(name)), systemImageName: "sparkles"
                    )
            """)
        }
        for agent in agents {
            do { try write(agent) } catch let failure as Failure {
                guard agents.count > 1 else { throw failure }
                left.append("// Left out: \(failure.problem). \(failure.fix).\n")
            }
        }
        let imports = (["AppIntents", "Swarm", "SwarmApple"] + modules.filter { !$0.isEmpty }).sorted().map { "import \($0)" }.joined(separator: "\n")
        return """
        // Written by `swift run agents intents`. It is ordinary code: change titles, phrases and answers as you like.
        // `swift run agents check` says so when an agent takes or gives something else than its intent here.
        \(left.joined())\(imports)
        \(parts.joined())
        /// Shows the agents in Shortcuts, in Spotlight and on the Action button, and lets Siri start them by these phrases.
        struct AgentShortcuts: AppShortcutsProvider {
            static var appShortcuts: [AppShortcut] {
        \(shortcuts.prefix(10).joined(separator: "\n"))
            }
        }

        """
    }

    /// Intents under this folder that don't fit their agent any more.
    static func problems(_ agents: [Blueprint], in folder: URL) -> [String: [Problem]] {
        var found: [String: [Problem]] = [:]
        let known = Dictionary(agents.map { ($0.name, $0) }) { first, _ in first }
        for (file, number, line) in lines(mark, in: folder) {
            let name = line.split(separator: " ").first.map(String.init) ?? ""
            // Another package's agent.
            guard let agent = known[name], (mark + line).trimmingCharacters(in: .whitespaces) != Intents.line(agent) else { continue }
            found[name, default: []].append(Problem(
                line: 0, problem: "The App Intent for \(name) was written for another version of it (\(file):\(number))",
                fix: "It now takes \(agent.takes.name) and gives \(agent.gives.name). Change the intent, and write this above it: \(Intents.line(agent))"
            ))
        }
        return found
    }

    /// What comes after a mark at the start of a line, in all Swift files under this folder.
    static func lines(_ mark: String, in folder: URL) -> [(file: String, number: Int, line: String)] {
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        var found: [(file: String, number: Int, line: String)] = []
        for case let file as URL in files {
            if ["node_modules", "DerivedData", "build"].contains(file.lastPathComponent) || file.pathExtension == "xcodeproj" { files.skipDescendants() }
            guard file.pathExtension == "swift", let text = try? String(contentsOf: file, encoding: .utf8), text.contains(mark) else { continue }
            for (index, line) in text.components(separatedBy: "\n").enumerated() where line.hasPrefix(mark) {
                found.append((file.lastPathComponent, index + 1, String(line.dropFirst(mark.count))))
            }
        }
        return found
    }
}
