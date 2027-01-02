/// What is different in an app that is spoken to.
func voiceFiles(_ name: String, _ docs: String, _ local: String?) -> [String: String] {
    let kit = "\(name)Kit"
    let guide = local == nil ? "Kit/\(docs)" : docs
    let pages = guide.replacing("USING_SWARM.md", with: "docs/using")
    return [
        "Kit/Sources/\(kit)/Agents.swift": """
        import Swarm

        public let readList = Tool<Nothing, [String]>("read_list", "What is on the shopping list.", does: .reads, sends: .nowhere)
        public let addToList = Tool<String, Nothing>("add_to_list", "Adds one thing to the shopping list.", does: .changes, sends: .nowhere)
        public let clearList = Tool<Nothing, Nothing>("clear_list", "Empties the shopping list.", does: .changes, sends: .nowhere)

        /// Keeps a shopping list. The same agent can be typed to.
        public let listHelper = #Agent("list_helper", "Keeps a shopping list.") { (message: Message) in
            return try await reply(\"""
            You keep this person's shopping list. Your answers are spoken, so use one or two short sentences, without lists or signs. \\
            Use the tools for everything about the list.
            \""", to: message, with: [readList, addToList, clearList], atMost: 6)
        }

        """,
        "Kit/Sources/agents/main.swift": """
        import Foundation
        import \(kit)
        import Swarm
        import SwarmCommands

        // For checks, and to type to the agent: swift run agents chat list_helper. The app has its own World, in App/World.swift.
        let here = try World("this machine", models: [.standard: Claude(apiKey: ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"] ?? "")], store: FileStore(URL(fileURLWithPath: ".swarm/runs")))
            .providing(readList) { ["milk"] }
            .providing(addToList) { thing in
                print("Added \\(thing)")
                return Nothing()
            }
            .providing(clearList) { Nothing() }

        // `check` also looks at the App Intents in the app.
        await Commands(here, agents: [listHelper], sources: URL(fileURLWithPath: "..")).main()

        """,
        "Kit/Tests/\(kit)Tests/AgentTests.swift": """
        import \(kit)
        import Swarm
        import SwarmTesting
        import Testing

        private func world(_ log: ToolLog) -> World {
            let model = Scripted(reach: .nowhere) { request in
                if !request.turns.isEmpty { return .answer("Milk is on the list.") }
                return request.about?["text"]?.text.contains("milk") == true ? .call(addToList, "milk") : .answer("Hello!")
            }
            return World("test", models: [.standard: model]).faking(readList, log, returning: []).faking(addToList, log).faking(clearList, log)
        }

        /// Spoken, without a microphone.
        @Test(.timeLimit(.minutes(1))) func aSpokenYesAddsIt() async throws {
            let log = ToolLog(), person = VoiceStandIn()
            let voice = VoiceChat(world(log).chat("kitchen", with: listHelper), ears: person, mouth: person, yesBySpeech: [addToList])
            let talking = Task { for try await _ in voice.start() {} }
            defer { talking.cancel() }

            person.says("We need milk")
            try await person.waits(for: "Shall I do this?")
            #expect(await log.inputs(of: addToList).isEmpty)
            person.says("Yes")
            try await person.waits(for: "Milk is on the list.")
            #expect(await log.inputs(of: addToList) == ["milk"])
        }

        """,
        "App/MainView.swift": """
        import \(kit)
        import Swarm
        import SwarmApple
        import SwiftUI

        struct MainView: View {
            // Adding may be agreed to by voice. Emptying the list needs a tap.
            @State private var voice = LiveVoice(world.chat("kitchen", with: listHelper), yesBySpeech: [addToList])
            @State private var things: [String] = []

            var body: some View {
                NavigationStack {
                    List(things, id: \\.self) { Text($0) }
                        .navigationTitle("\(name)")
                        .safeAreaInset(edge: .bottom) { VoiceButton(voice).padding() }
                }
                .task(id: voice.phase) { things = (try? await list.read()) ?? [] }
            }
        }

        """,
        "App/World.swift": """
        import Foundation
        import \(kit)
        import Swarm
        import SwarmApple

        /// Apple's model and this app's list. Nothing leaves the device.
        let world = World("phone", models: [.small: OnDevice(), .standard: OnDevice()], store: runs)
            .providing(readList) { try await list.read() }
            .providing(addToList) { thing in
                try await list.change { if !$0.contains(thing) { $0.append(thing) } }
                return Nothing()
            }
            .providing(clearList) {
                try await list.change { $0 = [] }
                return Nothing()
            }

        let list = ShoppingList()
        /// Of this app alone, also on a Mac without a sandbox.
        private let folder = URL.applicationSupportDirectory.appendingPathComponent("com.example.\(name.lowercased())")
        private let runs: any RunStore = {
            // Without a place to save, chats last as long as the app is open.
            if let files = try? FileStore(folder.appendingPathComponent("runs")) { return files }
            return MemoryStore()
        }()

        actor ShoppingList {
            private let file = folder.appendingPathComponent("list.json")

            func read() throws -> [String] {
                guard FileManager.default.fileExists(atPath: file.path) else { return [] }
                return try JSONDecoder().decode([String].self, from: Data(contentsOf: file))
            }

            func change(_ body: (inout [String]) -> Void) throws {
                var things = try read()
                body(&things)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(things).write(to: file, options: .atomic)
            }
        }

        """,
        "App/Checks.swift": """
        import \(kit)
        import Swarm
        import SwarmApple
        import SwarmTesting

        /// Run on the device when the app starts with `--check`. They use the real model, and no microphone.
        let checks: [DeviceCheck] = [
            DeviceCheck("adds milk after a spoken yes") {
                let log = ToolLog(), person = VoiceStandIn(wordSeconds: 0.05)
                let world = World("check", models: [.standard: OnDevice()]).faking(readList, log, returning: []).faking(addToList, log).faking(clearList, log)
                let voice = VoiceChat(world.chat("check", with: listHelper), ears: person, mouth: person, yesBySpeech: [addToList])
                let talking = Task { for try await _ in voice.start() {} }
                defer { talking.cancel() }
                person.says("Please put milk on the list")
                try await person.waits(for: "Shall I do this?", seconds: 60)
                person.says("Yes")
                for _ in 0 ..< 300 where await log.inputs(of: addToList).isEmpty { try await Task.sleep(for: .milliseconds(100)) }
                return await !log.inputs(of: addToList).isEmpty
            },
        ]

        """,
        "App/AgentIntents.swift": """
        // Written by `swift run agents intents`. It is ordinary code: change titles, phrases and answers as you like.
        // `swift run agents check` says so when an agent takes or gives something else than its intent here.
        import AppIntents
        import \(kit)
        import Swarm
        import SwarmApple

        // agent: list_helper 54275ff57e631d589832a4dba79c5342
        struct ListHelperIntent: LongRunningIntent, CancellableIntent {
            static let title: LocalizedStringResource = "List helper"
            static let description = IntentDescription("Keeps a shopping list.")
            /// On a locked iPhone the person unlocks it first. An agent without private data can have `.alwaysAllowed`.
            static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

            @Parameter(title: "Message", description: "What the person says") var text: String

            func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
                let result = try await runAgent(listHelper, Message(text), in: world)
                return .result(value: result, dialog: "\\(result)")
            }
        }

        /// Shows the agents in Shortcuts, in Spotlight and on the Action button, and lets Siri start them by these phrases.
        struct AgentShortcuts: AppShortcutsProvider {
            static var appShortcuts: [AppShortcut] {
                AppShortcut(
                    intent: ListHelperIntent(),
                    phrases: ["List helper with \\(.applicationName)", "List helper in \\(.applicationName)"],
                    shortTitle: "List helper", systemImageName: "cart"
                )
            }
        }

        """,
        "AGENTS.md": """
        # \(name)

        An iPhone app you talk to, with an agent written with Swarm. **Read `\(guide)` before you change the agent, then
        `\(pages)/chats.md`, `\(pages)/iphone.md` and `\(pages)/voice.md`.** Each is one page. If a file isn't there yet,
        run `swift package resolve` in `Kit`.

        - `Kit/Sources/\(kit)`: the agent and its tools. Import only `Swarm`, and keep app code out.
        - `App/World.swift`: the code behind each tool. `App/MainView.swift`: the screen.
        - After every change, in `Kit`: `swift build`, then `swift run agents check`, then `swift test`. The tests speak with a `VoiceStandIn`.
        - Type to the agent: `swift run agents chat list_helper "We need milk"`. It needs `ANTHROPIC_API_KEY`.
        - Build the app: `xcodebuild -project \(name).xcodeproj -scheme \(name) -destination 'generic/platform=iOS Simulator' -skipMacroValidation build`
        - The microphone, echo and the time to the first sound can only be judged on a real iPhone. `\(pages)/iphone.md` says how to run the checks there.
        - Every problem is printed with its line and what to write instead. Do that before trying something else.

        """,
    ]
}
