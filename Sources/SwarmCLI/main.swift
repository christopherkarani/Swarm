import Foundation

// Makes a new package with one agent, its test and its commands:
//
//     swift run swarm-cli new MyAgents
//     swift run swarm-cli new Shop --bot telegram
//     swift run swarm-cli new Letters --app
//     swift run swarm-cli new Kitchen --app --voice
//
// Everything else (`check`, `run`, `why`, `replay`, `mcp`) runs inside that package, because only it
// contains your agents.

let arguments = Array(CommandLine.arguments.dropFirst())

func stop(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

guard arguments.first == "new", arguments.count >= 2 else {
    stop("Use: swarm-cli new <Name> [--bot telegram|whatsapp | --app [--voice] [--siri]] [--swarm <path to a local Swarm>]\nThen, inside the new folder: swift run agents help")
}
let name = arguments[1]
guard name.first?.isLetter == true, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
    stop("Give a name of letters and numbers, such as MyAgents")
}
let folder = URL(fileURLWithPath: name, isDirectory: true)
guard !FileManager.default.fileExists(atPath: folder.path) else { stop("\(folder.path) already exists") }

var dependency = #".package(url: "https://github.com/christopherkarani/Swarm.git", branch: "rewrite")"#
var identity = "Swarm"
var local: String?
var docs = ".build/checkouts/Swarm/USING_SWARM.md"
if let index = arguments.firstIndex(of: "--swarm"), arguments.indices.contains(index + 1) {
    let path = URL(fileURLWithPath: arguments[index + 1], isDirectory: true).standardizedFileURL
    dependency = ".package(path: \"\(path.path)\")"
    local = path.path
    identity = path.lastPathComponent
    docs = "\(path.path)/USING_SWARM.md"
}

var bot: String?
if let index = arguments.firstIndex(of: "--bot") {
    guard arguments.indices.contains(index + 1), ["telegram", "whatsapp"].contains(arguments[index + 1]) else { stop("Use --bot telegram or --bot whatsapp") }
    bot = arguments[index + 1]
}

let isApp = arguments.contains("--app")

let files = bot == "telegram" ? botFiles(name, dependency, identity, docs) : bot == "whatsapp" ? whatsAppFiles(name, dependency, identity, docs) : isApp ? appFiles(name, dependency, identity, docs, local, siri: arguments.contains("--siri") ? arguments.contains("--voice") ? "list_helper" : "school_letter" : nil, isVoice: arguments.contains("--voice"))
    .merging(arguments.contains("--voice") ? voiceFiles(name, docs, local) : [:]) { $1 } : [
    "Package.swift": """
    // swift-tools-version: 6.2
    import PackageDescription

    let package = Package(
        name: "\(name)",
        platforms: [.macOS("27.0"), .iOS("27.0")],
        products: [.library(name: "\(name)", targets: ["\(name)"])],
        dependencies: [\(dependency)],
        targets: [
            // Agents and the tools they use, without any host code. Apps and servers share this.
            .target(name: "\(name)", dependencies: [.product(name: "Swarm", package: "\(identity)")]),
            // This machine's models and tools, and the commands: swift run agents help
            .executableTarget(name: "agents", dependencies: ["\(name)", .product(name: "SwarmCommands", package: "\(identity)")]),
            .testTarget(name: "\(name)Tests", dependencies: ["\(name)", .product(name: "SwarmTesting", package: "\(identity)")]),
        ]
    )

    """,
    "Sources/\(name)/Agents.swift": """
    import Swarm

    /// A date someone has to remember.
    @Generable public struct Reminder {
        public var title: String
        /// Such as 2027-01-31.
        public var day: String
    }

    public let addReminder = Tool<Reminder, Nothing>("add_reminder", "Adds one reminder.", does: .changes, sends: .nowhere)

    /// Finds the dates in a message and adds a reminder for each one.
    public let findDates = #Agent("find_dates", "Adds a reminder for every date in a message.") { (message: String) in
        let reminders = try await ask("List every date someone has to remember.", about: message, as: [Reminder].self)
        for reminder in reminders {
            try await addReminder(reminder)
        }
        return reminders.count
    }

    """,
    "Sources/agents/main.swift": """
    import Foundation
    import \(name)
    import Swarm
    import SwarmCommands

    let key = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"] ?? ""
    let runs = try FileStore(URL(fileURLWithPath: ".swarm/runs"))

    let here = World("this machine", models: [.standard: Claude(apiKey: key)], store: runs)
        .providing(addReminder) { reminder in
            let line = Data("\\(reminder.day) \\(reminder.title)\\n".utf8)
            let file = URL(fileURLWithPath: "reminders.txt")
            try ((try? Data(contentsOf: file)) ?? Data()).adding(line).write(to: file, options: .atomic)
            return Nothing()
        }

    await Commands(here, agents: [findDates]).main()

    extension Data {
        func adding(_ other: Data) -> Data { self + other }
    }

    """,
    "Tests/\(name)Tests/AgentTests.swift": """
    import \(name)
    import Swarm
    import SwarmTesting
    import Testing

    @Test func addsAReminderForEachDate() async throws {
        let log = ToolLog()
        let model = Scripted([.answer([Reminder(title: "Trip", day: "2027-01-31")])])
        let world = World("test", models: [.standard: model]).faking(addReminder, log)

        let run = try await world.start(findDates, "The trip is on 31 January.")
        #expect(run.question?.changes.count == 1)      // It asks before it changes anything.

        let done = try await world.approve(run)
        #expect(done.output == 1)
        #expect(await log.inputs(of: addReminder).map(\\.title) == ["Trip"])
    }

    """,
    "AGENTS.md": """
    # \(name)

    The agents here are written with Swarm. **Read `\(docs)` before you write or change one.** It is one page.
    If the file isn't there yet, run `swift package resolve`.

    - `Sources/\(name)`: agents and tool declarations. Import only `Swarm`, and keep host code out.
    - `Sources/agents/main.swift`: this machine's `World`, with the code behind each tool.
    - After every change: `swift build`, then `swift run agents check`, then `swift test`.
    - Every problem is printed with its line and what to write instead. Do that before trying something else.
    - Try an agent without a key: `swift run agents run find_dates '"Trip on 31 January"' --scripted '{"replies": [[{"title": "Trip", "day": "2027-01-31"}]]}'`
    - When a run goes wrong: `swift run agents why <run>`. After a fix: `swift run agents replay <run>`.

    """,
    ".gitignore": ".build/\n.swarm/\nPackage.resolved\n",
]

for (path, text) in files {
    let file = folder.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: file)
}
if bot != nil, let local { FileHandle.standardError.write(Data("Docker can't see \(local). Before you build the image, change Package.swift to the Swarm on GitHub.\n".utf8)) }
print(isApp ? """
Made \(name), an iPhone app. Next:
  cd \(name)/Kit
  swift run agents check && swift test
  open ../\(name).xcodeproj            (on a Mac with Xcode 27)
AGENTS.md says how to build it and check it on a real iPhone.
""" : bot != nil ? """
Made \(name), a bot. Next:
  cd \(name)
  swift test
  swift run bot chat shop_helper      (needs ANTHROPIC_API_KEY)
README.md says how to put it on a server.
""" : """
Made \(name). Next:
  cd \(name)
  swift run agents check
  swift test
""")
