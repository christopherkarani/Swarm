// What the snippets in the docs take for granted: agents, tools and values that
// the surrounding text describes. Add a name here only when a reader would see
// that it is a placeholder.

import Foundation
import Swarm

#if canImport(FoundationNetworking)
    @_exported import FoundationNetworking
#endif

// MARK: - Apple-only factories

#if !canImport(FoundationModels)
    /// Stand-ins, so snippets that use Foundation Models compile on Linux too.
    public extension InferenceProvider where Self == OpenAICompatibleProvider {
        static func foundationModels() -> OpenAICompatibleProvider { .openAICompatible(.ollama(model: "placeholder")) }
        static func foundationModels(instructions _: String) -> OpenAICompatibleProvider { foundationModels() }
        static func foundationModels(profile _: any DynamicAgentProfile) -> OpenAICompatibleProvider { foundationModels() }
        static func foundationModelsOwningToolLoop() -> OpenAICompatibleProvider { foundationModels() }
    }
#endif

// MARK: - Agents

private func makeAgent(_ name: String) -> Agent {
    do {
        return try Agent(name, configuration: .default.name(name))
    } catch {
        fatalError("\(error)")
    }
}

public let agent = makeAgent("agent")
public let analystAgent = makeAgent("analyst")
public let analyzeAgent = makeAgent("analyze")
public let bearAgent = makeAgent("bear")
public let billingAgent = makeAgent("billing")
public let bullAgent = makeAgent("bull")
public let fetchAgent = makeAgent("fetch")
public let firstAgent = makeAgent("first")
public let generalAgent = makeAgent("general")
public let leadAgent = makeAgent("lead")
public let mathAgent = makeAgent("math")
public let researchAgent = makeAgent("research")
public let riskAgent = makeAgent("risk")
public let salesAgent = makeAgent("sales")
public let secondAgent = makeAgent("second")
public let summaryAgent = makeAgent("summary")
public let supportAgent = makeAgent("support")
public let weatherAgent = makeAgent("weather")
public let writerA = makeAgent("writer_a")
public let writerAgent = makeAgent("writer")
public let writerB = makeAgent("writer_b")

// MARK: - Providers, tools and voice

public let myProvider: any InferenceProvider = .openAICompatible(.ollama(model: "placeholder"))
public let myCustomProvider: any InferenceProvider = .openAICompatible(.ollama(model: "placeholder"))

public struct PlaceholderInput: Codable, Sendable {}

// Swarm has its own CalculatorTool on Apple platforms.
#if !canImport(ObjectiveC)
public struct CalculatorTool: SwarmTool {
    public let name = "calculator"
    public let description = "Placeholder"
    public let parameters: [ToolParameter] = []
    public init() {}
    public func execute(_: PlaceholderInput) async throws -> String { "" }
}
#endif

public struct PriceTool: SwarmTool {
    public let name = "price"
    public let description = "Placeholder"
    public let parameters: [ToolParameter] = []
    public init() {}
    public func execute(_: PlaceholderInput) async throws -> String { "" }
}

public struct LookupTool: SwarmTool {
    public let name = "lookup"
    public let description = "Placeholder"
    public let parameters: [ToolParameter] = []
    public init() {}
    public func execute(_: PlaceholderInput) async throws -> String { "" }
}

public struct WeatherTool: SwarmTool {
    public let name = "weather"
    public let description = "Placeholder"
    public let parameters: [ToolParameter] = []
    public init() {}
    public func execute(_: PlaceholderInput) async throws -> String { "" }
}

public actor NoteStore {
    public init() {}
    public func add(_: String) throws {}
    public func delete(_: String) throws {}
}

public let noteStore = NoteStore()

public func confirmWithUser(_: String) async -> Bool { false }

public struct PlaceholderSpeechToText: SpeechToText {
    public func start() -> AsyncThrowingStream<SpeechTranscript, any Error> { AsyncThrowingStream { $0.finish() } }
    public func stop() async {}
}

public struct PlaceholderTextToSpeech: TextToSpeech {
    public func speak(_: String) async throws {}
    public func stop() async {}
}

public struct PlaceholderActivityDetector: VoiceActivityDetector {
    public func start() -> AsyncThrowingStream<VoiceActivityEvent, any Error> { AsyncThrowingStream { $0.finish() } }
    public func stop() async {}
}

public let mySpeechToText = PlaceholderSpeechToText()
public let myTextToSpeech = PlaceholderTextToSpeech()
public let myDetector = PlaceholderActivityDetector()
public let voice = VoiceSession(agent: agent, speechToText: mySpeechToText, textToSpeech: myTextToSpeech)

// MARK: - Workflows, jobs and workspaces

public let store = WorkflowCheckpointing.inMemory()
public let checkpointID = WorkflowCheckpointID("placeholder")
public let durable = Workflow().step(agent).durable.configured(id: checkpointID, store: store, policy: .everyStep)

public let tasks = [JobTask(name: "task", agent: agent, brief: "Placeholder")]
public let firstTasks = tasks
public func tasksDecidedFrom(_: JobProduct) -> [JobTask] { tasks }

public let bundledWorkspaceURL = URL(fileURLWithPath: "/tmp/workspace")
public let writableWorkspaceURL = URL(fileURLWithPath: "/tmp/notes")
public let cacheURL = URL(fileURLWithPath: "/tmp/cache")
public let workspace: AgentWorkspace = {
    do {
        return try AgentWorkspace(
            bundleRoot: bundledWorkspaceURL,
            writableRoot: writableWorkspaceURL,
            indexCacheRoot: cacheURL
        )
    } catch {
        fatalError("\(error)")
    }
}()

// MARK: - Seams an app implements

public struct PlaceholderEmbeddingProvider: EmbeddingProvider {
    public let dimensions = 1
    public let modelIdentifier = "placeholder"
    public func embed(_: String) async throws -> [Float] { [0] }
}

public let myEmbeddingProvider = PlaceholderEmbeddingProvider()
public let myCounter: any PromptTokenCounter = EstimatedPromptTokenCounter.shared
public let myObserver = LoggingObserver()

// MARK: - Values

public let audio = InferenceMessage.Attachment(id: "audio", kind: .audio, mimeType: "audio/wav", data: Data())
public let endpoint = URL(fileURLWithPath: "/tmp/endpoint")
public let transcript = "placeholder"
public let voiceId = "placeholder"

public let chatID = "chat-1"
public let chatsFolder = URL(fileURLWithPath: "/tmp/chats")
public let checkpointsURL = URL(fileURLWithPath: "/tmp/checkpoints")
public let speechURL = URL(fileURLWithPath: "/tmp/speech")
public let transcriptionsURL = URL(fileURLWithPath: "/tmp/transcriptions")
public let url = URL(fileURLWithPath: "/tmp/swarm")
public let key = "key"
public let pngData = Data()
public let wavData = Data()
