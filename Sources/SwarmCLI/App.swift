import SwarmCommands

/// The files of a new iPhone app. SwiftPM looks for the word after the `@` in `@\("main")`, so it can't stand here whole.
func appFiles(_ name: String, _ dependency: String, _ identity: String, _ docs: String, _ local: String?, siri: String? = nil, isVoice: Bool = false) -> [String: String] {
    let kit = "\(name)Kit"
    // The app's folder is above the package's.
    let guide = local == nil ? "Kit/\(docs)" : docs
    let pages = guide.replacing("USING_SWARM.md", with: "docs/using")
    var files = [
        "Kit/Package.swift": """
        // swift-tools-version: 6.2
        import PackageDescription

        let package = Package(
            name: "\(kit)",
            platforms: [.macOS("27.0"), .iOS("27.0")],
            products: [.library(name: "\(kit)", targets: ["\(kit)"])],
            dependencies: [\(dependency)],
            targets: [
                // Agents and the tools they use. The app, the tests and a server share this.
                .target(name: "\(kit)", dependencies: [.product(name: "Swarm", package: "\(identity)")]),
                // The commands: swift run agents help
                .executableTarget(name: "agents", dependencies: ["\(kit)", .product(name: "SwarmCommands", package: "\(identity)"), .product(name: "SwarmApple", package: "\(identity)")]),
                .testTarget(name: "\(kit)Tests", dependencies: ["\(kit)", .product(name: "SwarmTesting", package: "\(identity)")]),
            ]
        )

        """,
        "Kit/Sources/\(kit)/Agents.swift": """
        import Swarm

        /// A letter as text, as a photo, or both.
        @Generable public struct Letter {
            /// The words of the letter.
            public var text: String?
            /// A photo of the letter, when its words aren't there.
            public var photo: Image?
        }

        @Generable public struct SchoolDate {
            public var title: String
            /// Such as 2027-01-31.
            public var day: String
        }

        public let isOnCalendar = Tool<SchoolDate, Bool>("is_on_calendar", "Whether the calendar has this event.", does: .reads, sends: .nowhere)
        public let addEvent = Tool<SchoolDate, Nothing>("add_event", "Adds a calendar event.", does: .changes, sends: .nowhere)

        /// Puts a letter's dates on the calendar.
        public let schoolLetter = #Agent("school_letter", "Puts a letter's dates on the calendar.") { (letter: Letter) in
            let dates = try await ask("List every date in this school letter.", about: letter, as: [SchoolDate].self)
            for date in dates {
                if try await !isOnCalendar(date) {
                    try await addEvent(date)
                }
            }
            return dates.count
        }

        """,
        "Kit/Sources/agents/main.swift": """
        import Foundation
        import \(kit)
        import Swarm
        import SwarmCommands
        \(commandModel)
        // For checks and runs in Terminal. The app has its own World, in App/World.swift.
        let here = try World("this machine", models: [.standard: model], store: FileStore(URL(fileURLWithPath: ".swarm/runs")))
            .providing(isOnCalendar) { _ in false }
            .providing(addEvent) { date in
                print("\\(date.day) \\(date.title)")
                return Nothing()
            }

        // `check` also looks at the App Intents in the app.
        await Commands(here, agents: [schoolLetter], sources: URL(fileURLWithPath: "..")).main()

        """,
        "Kit/Tests/\(kit)Tests/AgentTests.swift": """
        import \(kit)
        import Swarm
        import SwarmTesting
        import Testing

        private let trip = SchoolDate(title: "Museum", day: "2027-01-31")

        @Test func asksAndThenAddsEachDate() async throws {
            let log = ToolLog()
            let world = World("test", models: [.standard: Scripted([.answer([trip])], reach: .nowhere)])
                .faking(isOnCalendar, log, returning: false)
                .faking(addEvent, log)

            let run = try await world.start(schoolLetter, Letter(text: "Museum on 31 January", photo: nil))
            #expect(run.question?.changes.map(\\.summary) == ["Adds a calendar event: title Museum, day 2027-01-31"])
            #expect(await log.inputs(of: addEvent).isEmpty)

            #expect(try await world.approve(run).output == 1)
            #expect(await log.inputs(of: addEvent).map(\\.title) == ["Museum"])
        }

        @Test func leavesOutWhatIsThere() async throws {
            let log = ToolLog()
            let world = World("test", models: [.standard: Scripted([.answer([trip])], reach: .nowhere)])
                .faking(isOnCalendar, log, returning: true)
                .faking(addEvent, log)
            #expect(try await world.start(schoolLetter, Letter(text: "Museum on 31 January", photo: nil)).status == .done)
            #expect(await log.inputs(of: addEvent).isEmpty)
        }

        """,
        "App/\(name)App.swift": """
        import \(kit)
        import Swarm
        import SwarmApple
        import SwiftUI

        @\("main") struct \(name)App: App {
            var body: some Scene {
                WindowGroup {
                    MainView().task { await DeviceCheck.runIfAsked(checks) }
                }
            }
        }

        """,
        "App/MainView.swift": """
        import \(kit)
        import PhotosUI
        import Swarm
        import SwarmApple
        import SwiftUI

        struct MainView: View {
            @State private var letter = LiveRun(schoolLetter, in: world)
            @State private var text = ""
            @State private var picked: PhotosPickerItem?
            @State private var photo: Swarm.Image?

            var body: some View {
                NavigationStack {
                    Form {
                        Section("Letter") {
                            TextField("Paste it here", text: $text, axis: .vertical).lineLimit(3 ... 10)
                            PhotosPicker(photo == nil ? "Or choose a photo" : "A photo is chosen", selection: $picked, matching: .images)
                        }
                        Button("Add its dates") { letter.start(Letter(text: text.isEmpty ? nil : text, photo: photo)) }
                            .disabled(letter.isBusy || text.isEmpty && photo == nil)
                        RunStatus(letter) { count in Text("Found \\(count) dates") }
                    }
                    .navigationTitle("\(name)")
                }
                .onChange(of: picked) {
                    Task { photo = try? await picked?.loadTransferable(type: Data.self).map { Swarm.Image($0) } }
                }
                // What was open when the app last closed goes on.
                .task { letter.carryOn() }
            }
        }

        """,
        "App/World.swift": """
        import EventKit
        import Foundation
        import \(kit)
        import Swarm
        import SwarmApple

        /// Apple's model and this device's calendar. The screen and the Shortcuts share it.
        let world = World("phone", models: [.small: OnDevice(), .standard: OnDevice()], store: runs)
            .providing(isOnCalendar) { date in try await calendar.has(date) }
            .providing(addEvent, happened: { date, context in
                // After a crash Swarm looks here first, and doesn't add it twice.
                try await calendar.has(date, key: context.key) ? Nothing() : nil
            }) { date, context in
                try await calendar.add(date, key: context.key)
                return Nothing()
            }

        private let calendar = Calendar()
        /// Of this app alone, also on a Mac without a sandbox.
        private let folder = URL.applicationSupportDirectory.appendingPathComponent("com.example.\(name.lowercased())")
        private let runs: any RunStore = {
            // Without a place to save, runs last as long as the app is open.
            if let files = try? FileStore(folder.appendingPathComponent("runs")) { return files }
            return MemoryStore()
        }()

        private actor Calendar {
            private let store = EKEventStore()

            private func events(on day: String) async throws -> (Date, [EKEvent]) {
                guard try await store.requestFullAccessToEvents() else { throw Failure(problem: "Allow the calendar in Settings first") }
                let date = try Date(day, strategy: .iso8601.year().month().day())
                let start = Foundation.Calendar.current.startOfDay(for: date)
                // Not every day has 24 hours.
                let end = Foundation.Calendar.current.date(byAdding: .day, value: 1, to: start)!
                return (start, store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil)))
            }

            func has(_ date: SchoolDate) async throws -> Bool {
                try await events(on: date.day).1.contains { $0.title?.localizedCaseInsensitiveCompare(date.title) == .orderedSame }
            }

            func add(_ date: SchoolDate, key: String) async throws {
                let (start, _) = try await events(on: date.day)
                let event = EKEvent(eventStore: store)
                event.title = date.title
                event.startDate = start
                event.endDate = start
                event.isAllDay = true
                event.calendar = store.defaultCalendarForNewEvents
                event.url = Self.link(key)
                try store.save(event, span: .thisEvent)
            }

            /// The key is the same each time one change is tried.
            func has(_ date: SchoolDate, key: String) async throws -> Bool {
                try await events(on: date.day).1.contains { $0.url == Self.link(key) }
            }

            private static func link(_ key: String) -> URL? { URL(string: "\(name.lowercased())://event/\\(key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")") }
        }

        """,
        "App/Checks.swift": """
        import \(kit)
        import Swarm
        import SwarmApple

        /// Run on the device when the app starts with `--check`. They use the real model, and a calendar that isn't real.
        let checks: [DeviceCheck] = [
            DeviceCheck("asks before it adds a date") {
                let run = try await trial(MemoryStore()).start(schoolLetter, sample)
                return run.question?.changes.contains { $0.summary.contains("2027-01-31") } == true
            },
            DeviceCheck("carries on after a yes") {
                let world = trial(MemoryStore())
                let run = try await world.start(schoolLetter, sample)
                return try await world.approve(run).status == .done
            },
        ]

        private let sample = Letter(text: "Dear parents, year 4 visits the museum on 31 January 2027.", photo: nil)
        private func trial(_ store: any RunStore) -> World {
            World("check", models: [.standard: OnDevice()], store: store)
                .providing(isOnCalendar) { _ in false }
                .providing(addEvent) { _ in Nothing() }
        }

        """,
        "App/AgentIntents.swift": """
        // Written by `swift run agents intents`. It is ordinary code: change titles, phrases and answers as you like.
        // `swift run agents check` says so when an agent takes or gives something else than its intent here.
        import AppIntents
        import \(kit)
        import Swarm
        import SwarmApple

        // agent: school_letter 929d56690bdf8ddd2b6755d293240e2e
        struct SchoolLetterIntent: LongRunningIntent, CancellableIntent {
            static let title: LocalizedStringResource = "School letter"
            static let description = IntentDescription("Puts a letter's dates on the calendar.")
            /// On a locked iPhone the person unlocks it first. An agent without private data can have `.alwaysAllowed`.
            static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

            @Parameter(title: "Text", description: "The words of the letter.") var text: String?
            @Parameter(title: "Photo", description: "A photo of the letter, when its words aren't there.", supportedContentTypes: [.image]) var photo: IntentFile?

            func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
                let result = try await runAgent(schoolLetter, Letter(text: text, photo: photo.map { Image($0) }), in: world)
                return .result(value: result, dialog: "Found \\(result) dates")
            }
        }

        /// Shows the agents in Shortcuts, in Spotlight and on the Action button, and lets Siri start them by these phrases.
        struct AgentShortcuts: AppShortcutsProvider {
            static var appShortcuts: [AppShortcut] {
                AppShortcut(
                    intent: SchoolLetterIntent(),
                    phrases: ["School letter with \\(.applicationName)", "School letter in \\(.applicationName)"],
                    shortTitle: "School letter", systemImageName: "envelope.open"
                )
            }
        }

        """,
        "\(name).xcodeproj/project.pbxproj": project(name, kit, local, siri: siri != nil, isVoice: isVoice),
        "AGENTS.md": """
        # \(name)

        An iPhone app whose agent is written with Swarm. **Read `\(guide)` before you change the agent, then
        `\(pages)/iphone.md`.** Each is one page. If a file isn't there yet, run `swift package resolve` in `Kit`.

        - `Kit/Sources/\(kit)`: the agent and its tools. Import only `Swarm`, and keep app code out.
        - `App/World.swift`: the code behind each tool, such as the calendar. `App/MainView.swift`: the screen.
        - `App/AgentIntents.swift`: what Shortcuts, Spotlight and Siri see. A new agent: `swift run agents intents`, and take over its intent.
        - After every change, in `Kit`: `swift build`, then `swift run agents check`, then `swift test`.
        - Build the app: `xcodebuild -project \(name).xcodeproj -scheme \(name) -destination 'generic/platform=iOS Simulator' -skipMacroValidation build`
        - On a real iPhone: build with `-destination 'platform=iOS,id=<udid>' -allowProvisioningUpdates DEVELOPMENT_TEAM=<team>`, install with
          `xcrun devicectl device install app --device <udid> <app>`, then start the checks in `App/Checks.swift` with
          `xcrun devicectl device process launch --console --device <udid> com.example.\(name.lowercased()) --check`. Read them with
          `xcrun devicectl device copy from --device <udid> --domain-type appDataContainer --domain-identifier com.example.\(name.lowercased()) --source Documents/swarm-check.json --destination check.json`.
        - \(siri != nil ? "Siri chooses the agents by itself (`App/SiriTools.swift`). Measure it on an iPhone with 27.3: `xcodebuild test -project \(name).xcodeproj -scheme \(name) -destination 'platform=iOS,id=<udid>' -allowProvisioningUpdates DEVELOPMENT_TEAM=<team>`. Leave the phone unlocked and alone meanwhile. First write 20 requests in `SiriTests`." : "Siri starts an agent by its set phrases. To let it choose by itself from iOS 27.3: `\(pages)/iphone.md`.")
        - An app that opens files from other apps needs `LSSupportsOpeningDocumentsInPlace` set to `YES`, or it doesn't build for the Mac.
        - Every problem is printed with its line and what to write instead. Do that before trying something else.

        """,
        ".gitignore": ".build/\n.swarm/\nPackage.resolved\nDerivedData/\nbuild/\nxcuserdata/\n.DS_Store\n",
    ]
    if let siri {
        files["App/SiriTools.swift"] = SiriTools.write([siri])
        files["SiriTests/SiriTests.swift"] = SiriTools.requests([siri], app: name, bundle: "com.example.\(name.lowercased())")
    }
    return files
}

/// The model of the commands in Terminal: the phone's own one where there is one, so that nothing leaves the Mac.
let commandModel = """

#if canImport(FoundationModels)
import SwarmApple
let model: any Model = OnDevice()
#else
// What the phone keeps to itself stays on this machine too. This is for a model in Ollama, and `--scripted` needs none.
let model: any Model = OpenAICompatible(url: URL(string: "http://localhost:11434/v1/chat/completions")!, model: "qwen3")
#endif

"""

/// An app target that takes every file in `App`, so that new files need no change here.
private func project(_ name: String, _ kit: String, _ local: String?, siri: Bool, isVoice: Bool) -> String {
    func id(_ number: Int) -> String { "5A000000000000000000" + (number < 10 ? "000" : "00") + String(number) }
    let swarm = local.map { path in
        """
        \(id(21)) = {isa = XCLocalSwiftPackageReference; relativePath = "\(path)"; };
        """
    } ?? """
    \(id(21)) = {isa = XCRemoteSwiftPackageReference; repositoryURL = "https://github.com/christopherkarani/Swarm.git"; requirement = {branch = rewrite; kind = branch; }; };
    """
    // Talks to Siri. Only when asked for, because it is of no use before iOS 27.3.
    let tests = !siri ? "" : """
    \(id(30)) = {isa = PBXNativeTarget; buildConfigurationList = \(id(31)); buildPhases = (\(id(34)), \(id(35))); buildRules = (); dependencies = (\(id(37))); fileSystemSynchronizedGroups = (\(id(36))); name = SiriTests; packageProductDependencies = (); productName = SiriTests; productReference = \(id(39)); productType = "com.apple.product-type.bundle.ui-testing"; };
    \(id(31)) = {isa = XCConfigurationList; buildConfigurations = (\(id(32)), \(id(33))); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; };
    \(id(32)) = {isa = XCBuildConfiguration; buildSettings = {\(testSettings(name))}; name = Debug; };
    \(id(33)) = {isa = XCBuildConfiguration; buildSettings = {\(testSettings(name))}; name = Release; };
    \(id(34)) = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
    \(id(35)) = {isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
    \(id(36)) = {isa = PBXFileSystemSynchronizedRootGroup; path = SiriTests; sourceTree = "<group>"; };
    \(id(37)) = {isa = PBXTargetDependency; target = \(id(5)); targetProxy = \(id(38)); };
    \(id(38)) = {isa = PBXContainerItemProxy; containerPortal = \(id(1)); proxyType = 1; remoteGlobalIDString = \(id(5)); remoteInfo = \(name); };
    \(id(39)) = {isa = PBXFileReference; explicitFileType = wrapper.cfbundle; includeInIndex = 0; path = SiriTests.xctest; sourceTree = BUILT_PRODUCTS_DIR; };
    """
    return """
    // !$*UTF8*$!
    {
        archiveVersion = 1;
        classes = {};
        objectVersion = 77;
        objects = {
            \(id(1)) = {isa = PBXProject; attributes = {BuildIndependentTargetsInParallel = 1; \(siri ? "TargetAttributes = {\(id(30)) = {TestTargetID = \(id(5)); }; }; " : "")}; buildConfigurationList = \(id(8)); developmentRegion = en; hasScannedForEncodings = 0; knownRegions = (en, Base); mainGroup = \(id(2)); minimizedProjectReferenceProxies = 1; packageReferences = (\(id(20)), \(id(21))); preferredProjectObjectVersion = 77; productRefGroup = \(id(4)); projectDirPath = ""; projectRoot = ""; targets = (\(id(5))\(siri ? ", \(id(30))" : "")); };
            \(id(2)) = {isa = PBXGroup; children = (\(id(3)), \(siri ? "\(id(36)), " : "")\(id(4))); sourceTree = "<group>"; };
            \(id(3)) = {isa = PBXFileSystemSynchronizedRootGroup; path = App; sourceTree = "<group>"; };
            \(id(4)) = {isa = PBXGroup; children = (\(id(6))\(siri ? ", \(id(39))" : "")); name = Products; sourceTree = "<group>"; };
            \(id(5)) = {isa = PBXNativeTarget; buildConfigurationList = \(id(9)); buildPhases = (\(id(14)), \(id(15)), \(id(16))); buildRules = (); dependencies = (); fileSystemSynchronizedGroups = (\(id(3))); name = \(name); packageProductDependencies = (\(id(22)), \(id(23)), \(id(24)), \(id(25))); productName = \(name); productReference = \(id(6)); productType = "com.apple.product-type.application"; };
            \(id(6)) = {isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = \(name).app; sourceTree = BUILT_PRODUCTS_DIR; };
            \(id(8)) = {isa = XCConfigurationList; buildConfigurations = (\(id(10)), \(id(11))); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; };
            \(id(9)) = {isa = XCConfigurationList; buildConfigurations = (\(id(12)), \(id(13))); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; };
            \(id(10)) = {isa = XCBuildConfiguration; buildSettings = {\(shared)DEBUG_INFORMATION_FORMAT = dwarf; ENABLE_TESTABILITY = YES; ONLY_ACTIVE_ARCH = YES; SWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG; SWIFT_OPTIMIZATION_LEVEL = "-Onone"; }; name = Debug; };
            \(id(11)) = {isa = XCBuildConfiguration; buildSettings = {\(shared)DEBUG_INFORMATION_FORMAT = "dwarf-with-dsym"; SWIFT_COMPILATION_MODE = wholemodule; VALIDATE_PRODUCT = YES; }; name = Release; };
            \(id(12)) = {isa = XCBuildConfiguration; buildSettings = {\(settings(name, isVoice))}; name = Debug; };
            \(id(13)) = {isa = XCBuildConfiguration; buildSettings = {\(settings(name, isVoice))}; name = Release; };
            \(id(14)) = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
            \(id(15)) = {isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (\(id(17)), \(id(18)), \(id(19)), \(id(26))); runOnlyForDeploymentPostprocessing = 0; };
            \(id(16)) = {isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
            \(id(17)) = {isa = PBXBuildFile; productRef = \(id(22)); };
            \(id(18)) = {isa = PBXBuildFile; productRef = \(id(23)); };
            \(id(19)) = {isa = PBXBuildFile; productRef = \(id(24)); };
            \(id(26)) = {isa = PBXBuildFile; productRef = \(id(25)); };
            \(id(20)) = {isa = XCLocalSwiftPackageReference; relativePath = Kit; };
            \(swarm)
            \(id(22)) = {isa = XCSwiftPackageProductDependency; productName = \(kit); };
            \(id(23)) = {isa = XCSwiftPackageProductDependency; package = \(id(21)); productName = Swarm; };
            \(id(24)) = {isa = XCSwiftPackageProductDependency; package = \(id(21)); productName = SwarmApple; };
            \(id(25)) = {isa = XCSwiftPackageProductDependency; package = \(id(21)); productName = SwarmTesting; };
            \(tests)
        };
        rootObject = \(id(1));
    }

    """
}

private let shared = "ALWAYS_SEARCH_USER_PATHS = NO; CLANG_ENABLE_MODULES = YES; IPHONEOS_DEPLOYMENT_TARGET = 27.0; MACOSX_DEPLOYMENT_TARGET = 27.0; SDKROOT = auto; SWIFT_VERSION = 6.0; "

private func testSettings(_ name: String) -> String {
    """
    CODE_SIGN_STYLE = Automatic; CURRENT_PROJECT_VERSION = 1; GENERATE_INFOPLIST_FILE = YES; IPHONEOS_DEPLOYMENT_TARGET = 27.3; MACOSX_DEPLOYMENT_TARGET = 27.3; \
    "IPHONEOS_DEPLOYMENT_TARGET[sdk=*27.0]" = 27.0; "IPHONEOS_DEPLOYMENT_TARGET[sdk=*27.1]" = 27.0; "IPHONEOS_DEPLOYMENT_TARGET[sdk=*27.2]" = 27.0; "MACOSX_DEPLOYMENT_TARGET[sdk=*27.0]" = 27.0; "MACOSX_DEPLOYMENT_TARGET[sdk=*27.1]" = 27.0; "MACOSX_DEPLOYMENT_TARGET[sdk=*27.2]" = 27.0; \
    MARKETING_VERSION = 1.0; \
    PRODUCT_BUNDLE_IDENTIFIER = "com.example.\(name.lowercased()).siritests"; PRODUCT_NAME = "$(TARGET_NAME)"; \
    SUPPORTED_PLATFORMS = "iphoneos iphonesimulator macosx"; TARGETED_DEVICE_FAMILY = "1,2"; TEST_TARGET_NAME = \(name); 
    """
}

private func settings(_ name: String, _ isVoice: Bool) -> String {
    """
    CODE_SIGN_STYLE = Automatic; CURRENT_PROJECT_VERSION = 1; ENABLE_PREVIEWS = YES; GENERATE_INFOPLIST_FILE = YES; \
    \(isVoice ? "INFOPLIST_KEY_NSMicrophoneUsageDescription = \"To hear what you say.\"" : "INFOPLIST_KEY_NSCalendarsFullAccessUsageDescription = \"To add the dates from your letters.\""); \
    INFOPLIST_KEY_UIApplicationSceneManifest_Generation = YES; INFOPLIST_KEY_UILaunchScreen_Generation = YES; \
    LD_RUNPATH_SEARCH_PATHS = ("$(inherited)", "@executable_path/Frameworks", "@executable_path/../Frameworks"); MARKETING_VERSION = 1.0; \
    PRODUCT_BUNDLE_IDENTIFIER = "com.example.\(name.lowercased())"; PRODUCT_NAME = "$(TARGET_NAME)"; \
    SUPPORTED_PLATFORMS = "iphoneos iphonesimulator macosx"; SWIFT_EMIT_LOC_STRINGS = YES; TARGETED_DEVICE_FAMILY = "1,2"; 
    """
}
