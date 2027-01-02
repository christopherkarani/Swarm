import Foundation
import Swarm

/// Turns the App Intents of all agents into tools that Siri chooses by itself, and measures whether it chooses well.
///
/// One Siri tool hides every App Shortcut of an app from Siri, so this covers the whole app at once.
package enum SiriTools {
    private static let mark = "// siri tool: "

    package static func write(_ agents: [String]) -> String {
        """
        // Written by `swift run agents siri`. Siri can choose these agents by what a person says, without a set phrase.
        // One Siri tool hides all App Shortcuts of the app from Siri, so every agent has to be here. They stay in Shortcuts,
        // Spotlight and on the Action button. Without this file, Siri listens for the set phrases again.
        // It needs Xcode 27.3, and does nothing in the simulator. Until Apple opens this to the App Store, it works only in
        // builds from Xcode and for internal testers in TestFlight.
        #if canImport(SiriEvaluations)
        import AppIntents

        \(agents.map { """
        \(mark)\($0)
        @available(iOS 27.3, macOS 27.3, *)
        extension \(Intents.typeName($0))Intent: ToolIntent {}

        """ }.joined(separator: "\n"))
        #endif

        """
    }

    package static func requests(_ agents: [String], app: String, bundle: String) -> String {
        """
        // Written by `swift run agents siri --requests`. Asks the real Siri on a real iPhone, and counts how often it chooses the right agent.
        // The agents only pretend to work meanwhile: nothing is changed, and no model is asked.
        #if canImport(SiriEvaluations)
        import AppIntentsTesting
        import Evaluations
        import SiriEvaluations
        import Testing
        import XCUIAutomation

        /// What people say, and the intent that should run. Write 20 or more: short ones, roundabout ones, with other words than
        /// the agent's own, and some that are easy to confuse. The app's name has to be in each.
        private let requests: [(say: String, intent: String)] = [
        \(agents.map { "    (\(Intents.literal("In \(app), \(Intents.title($0).lowercased())")), \"\(Intents.typeName($0))Intent\")," }.joined(separator: "\n"))
        ]

        private let app = IntentDefinitions(bundleIdentifier: \(Intents.literal(bundle)))

        struct Choices: Evaluation {
            let name = "Siri chooses the right agent"
            let dataset = SiriScenarioLoader {
                requests.map { request in
                    SiriScenario {
                        UserTurn(request.say) {
                            Calls { app.intents[request.intent] }
                        }
                    }
                }
            }

            func subject(from sample: SiriScenario) async throws -> SiriScenarioSubject {
                // Makes the agents pretend for the next 30 minutes, or until the app is opened by hand.
                await MainActor.run {
                    let app = XCUIApplication(bundleIdentifier: \(Intents.literal(bundle)))
                    app.launchArguments = ["--siri-test"]
                    app.launch()
                }
                return try await SiriService.run(scenario: sample)
            }

            var evaluators: Evaluators { SiriExpectationEvaluator() }
            func aggregateMetrics(using aggregator: inout MetricsAggregator) { Self.computeSiriMetrics(into: &aggregator) }
        }

        @Suite(.serialized) struct SiriTests {
            /// 18 of 20.
            @Test(.evaluates(Choices())) func choosesTheRightAgent() async throws {
                #expect(requests.count >= 20, "Write more requests first")
                #expect(EvaluationContext.current.result.aggregateValue(.mean(of: .intentsAllPass)) ?? 0 >= 0.9)
            }
        }
        #endif

        """
    }

    /// What keeps Siri from choosing well. Nothing while no agent is a Siri tool.
    static func problems(_ agents: [Blueprint], in folder: URL) -> [String: [Problem]] {
        let listed = Set(Intents.lines(mark, in: folder).map { $0.line.trimmingCharacters(in: .whitespaces) })
        guard !listed.isEmpty else { return [:] }
        var found: [String: [Problem]] = [:]
        func add(_ agent: Blueprint, _ problem: String, _ fix: String) { found[agent.name, default: []].append(Problem(line: 0, problem: problem, fix: fix)) }
        for agent in agents {
            if !listed.contains(agent.name) {
                add(agent, "Siri can't start \(agent.name) any more: other agents are Siri tools, and that hides all App Shortcuts from Siri",
                    "Run `agents siri` and take over its lines, or delete the file with the Siri tools")
            }
            if agent.about.isEmpty { add(agent, "Siri chooses by what an agent says about itself, and \(agent.name) says nothing", #"Write #Agent("\#(agent.name)", "What it does, for someone who doesn't know the app.")"#) }
            if let other = agents.first(where: { $0.name != agent.name && !$0.about.isEmpty && $0.about == agent.about }) {
                add(agent, "\(agent.name) and \(other.name) say the same about themselves, so Siri can't tell them apart", "Say in each what the other doesn't do")
            }
            if case .record(let record, _, let fields) = agent.takes, agent.takes != Message.shape {
                for field in fields where field.about.isEmpty {
                    add(agent, "Siri fills in `\(field.name)` from what a person says, and it has no description",
                        "Write a comment with /// above it in \(record), such as its format or unit. Then run `agents intents` and take over the parameter")
                }
            }
        }
        return found
    }
}
