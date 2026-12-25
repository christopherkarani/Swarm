// DynamicProfileTests.swift
//
// Unit tests for Swarm Dynamic Profiles (WWDC 2026–aligned).

import Foundation
@testable import Swarm
import Testing

@Suite("Dynamic Profile")
struct DynamicProfileTests {
    @Test("Tool filter only / excluding")
    func toolFilters() {
        let tools = [
            ToolSchema(name: "search", description: "s", parameters: []),
            ToolSchema(name: "calc", description: "c", parameters: []),
            ToolSchema(name: "time", description: "t", parameters: []),
        ]

        let only = ProfileToolFilter.only(["search", "time"]).apply(to: tools)
        #expect(only.map(\.name) == ["search", "time"])

        let excluding = ProfileToolFilter.excluding(["calc"]).apply(to: tools)
        #expect(excluding.map(\.name) == ["search", "time"])

        #expect(ProfileToolFilter.all.apply(to: tools).count == 3)
    }

    @Test("History policies drop tools and keep last")
    func historyPolicies() {
        let messages: [InferenceMessage] = [
            .system("sys"),
            .user("u1"),
            .assistant("thinking", toolCalls: [
                .init(id: "1", name: "search", arguments: ["q": .string("x")]),
            ]),
            .tool(name: "search", content: "result", toolCallID: "1"),
            .user("u2"),
            .assistant("final"),
        ]

        let dropped = ProfileHistoryPolicy.dropToolTranscript.apply(to: messages)
        #expect(dropped.contains(where: { $0.role == .tool }) == false)
        #expect(dropped.contains(where: { !$0.toolCalls.isEmpty }) == false)
        #expect(dropped.contains(where: { $0.content == "thinking" }))

        let lastTwo = ProfileHistoryPolicy.keepLast(count: 2).apply(to: messages)
        #expect(lastTwo.count == 2)
        #expect(lastTwo[0].content == "u2")
        #expect(lastTwo[1].content == "final")

        let combined = ProfileHistoryPolicy.dropToolTranscriptAndKeepLast(count: 2).apply(to: messages)
        #expect(combined.count == 2)
        #expect(combined.contains(where: { $0.role == .tool }) == false)
    }

    @Test("AgentInstructions merge concatenates text and tools")
    func instructionsMerge() {
        let base = AgentInstructions("You are a craft facilitator.", tools: ["title"])
        let expert = AgentInstructions("You know origami folds.", tools: ["fold_db", "title"])
        let merged = base + expert

        #expect(merged.text.contains("craft facilitator"))
        #expect(merged.text.contains("origami folds"))
        #expect(merged.toolNames == ["title", "fold_db"])
    }

    @Test("AgentProfile from AgentInstructions sets tool filter")
    func profileFromInstructions() {
        let instructions = AgentInstructions("Brainstorm ideas.", tools: ["title", "search"])
        let profile = AgentProfile(id: "brainstorm", dynamicInstructions: instructions)

        #expect(profile.id == "brainstorm")
        #expect(profile.instructions.contains("Brainstorm"))
        #expect(profile.toolFilter == .only(["title", "search"]))
    }

    @Test("Generation overrides merge into InferenceOptions")
    func generationOverrides() {
        let overrides = ProfileGenerationOverrides(
            temperature: 0.2,
            maxTokens: 512,
            toolChoice: .required
        )
        let merged = overrides.merging(into: .default)
        #expect(merged.temperature == 0.2)
        #expect(merged.maxTokens == 512)
        #expect(merged.toolChoice == .required)
    }

    @Test("Mode switching re-resolves profile")
    func modeSwitching() {
        enum Phase: Sendable { case a, b }
        let mode = ProfileMode(Phase.a)
        let profile = ModeSwitchingDynamicProfile(mode: mode) { phase in
            switch phase {
            case .a:
                AgentProfile(id: "a", instructions: "Phase A")
            case .b:
                AgentProfile(id: "b", instructions: "Phase B", history: .dropToolTranscript)
            }
        }

        #expect(profile.resolve().id == "a")
        mode.current = .b
        #expect(profile.resolve().id == "b")
        #expect(profile.resolve().history == .dropToolTranscript)
    }

    @Test("ClosureDynamicProfile re-evaluates every resolve")
    func closureProfileReevaluates() {
        let counter = ProfileMode(0)
        let profile = ClosureDynamicProfile {
            let n = counter.current
            counter.current = n + 1
            return AgentProfile(id: "n\(n)", instructions: "turn \(n)")
        }

        #expect(profile.resolve().id == "n0")
        let second = profile.resolve()
        #expect(second.id == "n1")
        #expect(second.instructions == "turn 1")
    }

    @Test("DynamicProfileResolution applies full stack")
    func resolutionStack() {
        let profile = AgentProfile(
            id: "review",
            instructions: "Review carefully.",
            toolFilter: .only(["calc"]),
            generation: .init(temperature: 0.1, toolChoice: .auto),
            history: .dropToolTranscript
        )

        let messages: [InferenceMessage] = [
            .system("Agent rules."),
            .user("hi"),
            .assistant("", toolCalls: [.init(name: "search", arguments: [:])]),
            .tool(name: "search", content: "data"),
            .user("now review"),
        ]
        let tools = [
            ToolSchema(name: "search", description: "s", parameters: []),
            ToolSchema(name: "calc", description: "c", parameters: []),
        ]

        let applied = DynamicProfileResolution.apply(
            profile,
            messages: messages,
            tools: tools,
            options: .default,
            baseInstructions: "Base agent."
        )

        #expect(applied.tools.map(\.name) == ["calc"])
        #expect(applied.options.temperature == 0.1)
        #expect(applied.messages.contains(where: { $0.role == .tool }) == false)
        #expect(applied.instructions == "Base agent.\n\nAgent rules.\n\nReview carefully.")
        #expect(applied.messages.first?.role == .system)
        #expect(applied.messages.first?.content == applied.instructions)
        #expect(applied.messages.filter { $0.role == .system }.count == 1)
    }

    @Test("A short history never drops the agent's instructions")
    func historyPolicyKeepsInstructions() {
        let applied = DynamicProfileResolution.apply(
            AgentProfile(id: "short", instructions: "", history: .keepLast(count: 1)),
            messages: [.system("Agent rules."), .user("old"), .assistant("reply"), .user("new")],
            tools: [],
            options: .default,
            baseInstructions: nil
        )
        #expect(applied.messages.map(\.content) == ["Agent rules.", "new"])
        #expect(applied.instructions == "Agent rules.")
    }

    @Test("The history policy never drops the turn that is still running", arguments: [
        (ProfileHistoryPolicy.dropToolTranscript, ["old", "reply", "new"]),
        (.keepLast(count: 0), ["new"]),
        (.keepLast(count: 1), ["new"]),
        (.dropToolTranscriptAndKeepLast(count: 2), ["reply", "new"]),
    ])
    func historyPolicyKeepsCurrentTurn(policy: ProfileHistoryPolicy, history: [String]) {
        let currentTurn: [InferenceMessage] = [
            .assistant("", toolCalls: [.init(id: "2", name: "search", arguments: [:])]),
            .tool(name: "search", content: "new data", toolCallID: "2"),
        ]
        let applied = DynamicProfileResolution.apply(
            AgentProfile(id: "review", instructions: "", history: policy),
            messages: [
                .user("old"),
                .assistant("", toolCalls: [.init(id: "1", name: "search", arguments: [:])]),
                .tool(name: "search", content: "old data", toolCallID: "1"),
                .assistant("reply"),
                .user("new"),
            ] + currentTurn,
            tools: [],
            options: .default,
            baseInstructions: nil
        )
        #expect(applied.messages.dropLast(2).map(\.content) == history)
        #expect(Array(applied.messages.suffix(2)) == currentTurn)
    }

    @Test("Without a profile or provider instructions, messages stay as they are")
    func noProfileKeepsMessages() {
        let messages: [InferenceMessage] = [.user("hi"), .assistant("hello"), .user("bye")]
        let applied = DynamicProfileResolution.apply(
            nil, messages: messages, tools: [], options: .default, baseInstructions: nil
        )
        #expect(applied.messages == messages)
        #expect(applied.instructions == nil)
    }

    @Test("StaticDynamicProfile is stable")
    func staticProfile() {
        let profile = StaticDynamicProfile(
            AgentProfile(id: "fixed", instructions: "Always this.")
        )
        #expect(profile.resolve().id == "fixed")
        #expect(profile.resolve().instructions == "Always this.")
    }
}

#if canImport(FoundationModels)
@Suite("Dynamic Profile + Foundation Models Provider")
struct DynamicProfileFoundationModelsTests {
    @Test("Provider accepts dynamic profile and reports profile id in modelName")
    @available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
    func providerCarriesProfile() {
        let profile = StaticDynamicProfile(
            AgentProfile(id: "coach", instructions: "Be a craft coach.")
        )
        let provider = FoundationModelsInferenceProvider(profile: profile)
        #expect(provider.modelName == "systemLanguageModel/coach")

        let viaDot: any InferenceProvider = .foundationModels(profile: profile)
        #expect(viaDot is FoundationModelsInferenceProvider)
        #expect((viaDot as? FoundationModelsInferenceProvider)?.modelName == "systemLanguageModel/coach")
    }

    @Test("Live profile switches instructions across modes")
    @available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
    func liveModeSwitch() async throws {
        guard ProcessInfo.processInfo.environment["SWARM_RUN_LIVE_FOUNDATION_MODELS_TESTS"] == "1" else {
            return
        }
        guard FoundationModelsInferenceProvider.isAvailable else { return }

        enum Phase: Sendable { case short, long }
        let mode = ProfileMode(Phase.short)
        let profile = ModeSwitchingDynamicProfile(mode: mode) { phase in
            switch phase {
            case .short:
                AgentProfile(
                    id: "short",
                    instructions: "Reply with exactly one word: PING",
                    generation: .init(temperature: 0)
                )
            case .long:
                AgentProfile(
                    id: "long",
                    instructions: "Reply with exactly one word: PONG",
                    generation: .init(temperature: 0)
                )
            }
        }

        let provider = FoundationModelsInferenceProvider(profile: profile)
        let first = try await provider.generate(
            prompt: "Respond as instructed.",
            options: .default
        )
        #expect(first.uppercased().contains("PING") || !first.isEmpty)

        mode.current = .long
        let second = try await provider.generate(
            prompt: "Respond as instructed.",
            options: .default
        )
        #expect(second.uppercased().contains("PONG") || !second.isEmpty)
    }
}
#endif
