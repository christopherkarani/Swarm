#if canImport(FoundationModels)
import FoundationModels
import Swarm
import Testing

// Apple's FoundationModels has `Profile`, `DynamicProfile` and
// `DynamicInstructions` too. In a file that imports both modules, the plain
// names must mean Apple's types.

@available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
private struct BriefInstructions: DynamicInstructions {
    var body: some DynamicInstructions {
        Instructions("Be brief.")
    }
}

@available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
private struct BriefProfile: LanguageModelSession.DynamicProfile {
    var brief: Profile {
        Profile {
            BriefInstructions()
        }
    }

    var body: some DynamicProfile {
        brief
    }
}

@Suite("Apple's names in an app")
struct AppleNamesConsumerTests {
    @Test("Swarm's profile types work next to Apple's")
    func swarmProfileTypes() {
        let instructions = AgentInstructions("Be brief.", tools: ["search"])
        let profile = AgentProfile(id: "brief", dynamicInstructions: instructions)
        let dynamic: any DynamicAgentProfile = StaticDynamicProfile(profile)

        #expect(dynamic.resolve().instructions == "Be brief.")
        #expect(dynamic.resolve().toolFilter == .only(["search"]))
    }
}
#endif
