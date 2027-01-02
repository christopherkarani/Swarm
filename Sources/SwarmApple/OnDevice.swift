#if canImport(FoundationModels)
import Foundation
import FoundationModels
import ImageIO
import Swarm

/// Apple's model on this device. Nothing leaves it.
///
/// ```swift
/// let world = World("phone", models: [.small: OnDevice(), .standard: OnDevice()], store: store)
/// ```
///
/// Each reply is a session of its own, and Swarm keeps what was said. That is what lets a run stop and carry on
/// after the app was closed.
public struct OnDevice: Swarm.Model {
    public let reach: Reach = .nowhere
    private let model: SystemLanguageModel
    private let temperature: Double?
    private let seconds: Double

    /// - Parameters:
    ///   - model: Such as `SystemLanguageModel(useCase: .contentTagging)`.
    ///   - temperature: Lower gives steadier answers. Nil leaves it to Apple.
    ///   - seconds: The longest one reply may take. After that the run is saved, and can be carried on later.
    public init(_ model: SystemLanguageModel = .default, temperature: Double? = nil, seconds: Double = 120) {
        self.model = model
        self.temperature = temperature
        self.seconds = seconds
    }

    /// Why the model can't be used now, in words for the person, or nil if it can.
    public var problem: String? {
        switch model.availability {
        case .available: nil
        case .unavailable(.deviceNotEligible): "This device doesn't support Apple Intelligence"
        case .unavailable(.appleIntelligenceNotEnabled): "Apple Intelligence is turned off in Settings"
        case .unavailable(.modelNotReady): "Apple's model is still being downloaded"
        case .unavailable: "Apple's model isn't available"
        }
    }

    public func reply(to request: ModelRequest) async throws -> ModelReply {
        if let problem {
            if case .unavailable(.modelNotReady) = model.availability { throw ModelError.unavailable(problem, retryAfter: 300) }
            throw ModelError.misconfigured(problem)
        }
        let opening = Wording.opening(request)
        guard opening.images.isEmpty || model.capabilities.contains(.vision) else { throw ModelError.refused("Apple's model can't look at pictures on this device") }
        // Apple's model has gone silent before, without an error, and then doesn't notice a cancelled task either.
        return try await withDeadline(seconds) {
            try await answer(request, opening.text, opening.images)
        }
    }

    private static func attachment(_ image: Swarm.Image) throws -> Attachment<ImageAttachmentContent> {
        guard let data = Data(base64Encoded: image.base64), let source = CGImageSourceCreateWithData(data as CFData, nil),
              let picture = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw ModelError.refused("The picture can't be read") }
        // Photos are often stored on their side, with a note that says so.
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let turned = (properties?[kCGImagePropertyOrientation] as? UInt32).flatMap(CGImagePropertyOrientation.init(rawValue:))
        return Attachment(picture, orientation: turned)
    }

    private func answer(_ request: ModelRequest, _ text: String, _ images: [Swarm.Image]) async throws -> ModelReply {
        let plan = Plan(request)
        let session = LanguageModelSession(model: model, instructions: Wording.system + plan.instructions)
        let options = GenerationOptions(temperature: temperature)
        do {
            let words = plan.prompt(text, request)
            let pictures = try images.map(Self.attachment)
            let prompt = Prompt { words; pictures }
            guard let schema = try plan.schema() else {
                let reply = try await session.respond(to: prompt, options: options)
                return ModelReply(.answer(request.wants == .nothing ? .null : .string(reply.content)), model: "Apple on-device", inputTokens: reply.usage.input.totalTokenCount, outputTokens: reply.usage.output.totalTokenCount)
            }
            let reply = try await session.respond(to: prompt, schema: schema, options: options)
            let value = try JSONDecoder().decode(Value.self, from: Data(reply.content.jsonString.utf8))
            return ModelReply(plan.read(value, request), model: "Apple on-device", inputTokens: reply.usage.input.totalTokenCount, outputTokens: reply.usage.output.totalTokenCount)
        } catch {
            throw Self.sorted(error)
        }
    }

    /// Sorts Apple's errors by what can be done about them.
    static func sorted(_ error: any Error) -> any Error {
        switch error {
        case is CancellationError, is ModelError: return error
        case let error as LanguageModelError:
            switch error {
            case .rateLimited(let details): return ModelError.unavailable("Apple's model is busy", retryAfter: details.resetDate.map { max(1, $0.timeIntervalSinceNow) })
            case .timeout: return ModelError.unavailable("Apple's model took too long")
            case .contextSizeExceeded(let details):
                return ModelError.refused("This is too long for Apple's model: \(details.tokenCount) tokens, and it takes \(details.contextSize). Split it with `collect`, or use a larger model")
            case .guardrailViolation: return ModelError.refused("Apple's safety check stopped this")
            case .refusal: return ModelError.refused("Apple's model declined this")
            case .unsupportedLanguageOrLocale: return ModelError.refused("Apple's model doesn't know this language")
            default: return ModelError.refused("\(error)")
            }
        case is SystemLanguageModel.Error: return ModelError.unavailable("Apple's model isn't ready", retryAfter: 60)
        default: return ModelError.refused("\(error)")
        }
    }
}

/// Returns what `work` gives, or throws after `seconds` even if `work` never stops.
func withDeadline<Result: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async throws -> Result) async throws -> Result {
    let (results, send) = AsyncThrowingStream.makeStream(of: Result.self)
    let working = Task {
        do { send.yield(try await work()); send.finish() } catch { send.finish(throwing: error) }
    }
    let clock = Task {
        try await Task.sleep(for: .seconds(seconds))
        send.finish(throwing: ModelError.unavailable("Apple's model didn't answer in \(Int(seconds)) seconds", retryAfter: 60))
    }
    defer { working.cancel(); clock.cancel() }
    // A cancelled task ends the loop with nothing.
    for try await result in results { return result }
    throw CancellationError()
}

/// How one request is put to a session.
///
/// With tools, the model fills in a form: use one of the tools, or finish with an answer. Apple's own tool calling
/// would run the tools inside the session, where a run couldn't stop to ask a person.
struct Plan {
    private static let finish = "finish"
    private let wants: Shape
    private let tools: [Contract]

    init(_ request: ModelRequest) {
        wants = request.wants
        tools = request.mustAnswer ? [] : request.tools
    }

    var instructions: String {
        guard !tools.isEmpty else { return "" }
        let list = tools.map { "- \($0.name): \($0.about)" }.joined(separator: "\n")
        return "\n\nWork towards the goal one step at a time. In each reply, use one of these tools, or choose `\(Self.finish)` when the goal is met:\n\(list)"
    }

    func prompt(_ opening: String, _ request: ModelRequest) -> String {
        var parts = [opening]
        if !request.turns.isEmpty {
            let steps = request.turns.flatMap { turn -> [String] in
                guard case .calls(let calls) = turn.reply.content else { return [] }
                return calls.map { call in
                    let result = turn.results.first { $0.id == call.id }
                    return "Used \(call.tool) with \(call.input.json)\n\(result?.isError == true ? "It failed" : "Result"): \(result?.text ?? "")"
                }
            }
            parts.append("<done so far>\n\(steps.joined(separator: "\n"))\n</done so far>")
        }
        if let closing = Wording.closing(request) { parts.append(closing) }
        return parts.joined(separator: "\n\n")
    }

    /// Nil when plain text is enough.
    func schema() throws -> GenerationSchema? {
        var forms = Forms()
        if tools.isEmpty {
            if wants == .text || wants == .nothing { return nil }
            let root = DynamicGenerationSchema(name: "Reply", properties: [forms.property("answer", "", wants)])
            return try GenerationSchema(root: root, dependencies: forms.dependencies)
        }
        var choices = tools.map { tool in
            var properties = [Self.action(tool.name)]
            if tool.takes != .nothing { properties.append(forms.property("input", "What to give \(tool.name)", tool.takes)) }
            return DynamicGenerationSchema(name: "Use_\(tool.name)", description: tool.about, properties: properties)
        }
        var last = [Self.action(Self.finish)]
        if wants != .nothing { last.append(forms.property("answer", "The final answer", wants)) }
        choices.append(DynamicGenerationSchema(name: "Finish", description: "The goal is met", properties: last))
        let next = DynamicGenerationSchema(name: "Next", anyOf: choices)
        let root = DynamicGenerationSchema(name: "Reply", properties: [.init(name: "next", schema: next)])
        return try GenerationSchema(root: root, dependencies: forms.dependencies)
    }

    private static func action(_ name: String) -> DynamicGenerationSchema.Property {
        .init(name: "action", schema: DynamicGenerationSchema(name: "Action_\(name)", anyOf: [name]))
    }

    func read(_ reply: Value, _ request: ModelRequest) -> ModelReply.Content {
        guard !tools.isEmpty else { return .answer((reply["answer"] ?? .null).fitted(to: wants)) }
        let next = reply["next"] ?? .null
        guard let name = next["action"]?.text, let tool = tools.first(where: { $0.name == name }) else {
            return .answer((next["answer"] ?? .null).fitted(to: wants))
        }
        return .calls([.init(id: "\(request.turns.count)", tool: name, input: (next["input"] ?? .null).fitted(to: tool.takes))])
    }
}

/// Turns shapes into Apple's schemas. Every type is described once and then named.
struct Forms {
    private(set) var dependencies: [DynamicGenerationSchema] = []
    private var names: [Shape: String] = [:]

    mutating func property(_ name: String, _ about: String, _ shape: Shape) -> DynamicGenerationSchema.Property {
        var shape = shape, isOptional = false
        while case .optional(let inner) = shape { (shape, isOptional) = (inner, true) }
        let hint = switch shape {
        case .date: "Such as 2027-01-31T09:00:00Z"
        case .link: "A web address"
        default: ""
        }
        let text = [about, hint].filter { !$0.isEmpty }.joined(separator: ". ")
        return .init(name: name, description: text.isEmpty ? nil : text, schema: schema(shape), isOptional: isOptional)
    }

    private mutating func schema(_ shape: Shape) -> DynamicGenerationSchema {
        switch shape {
        case .text, .date, .link, .image, .nothing: return DynamicGenerationSchema(type: String.self)
        case .integer: return DynamicGenerationSchema(type: Int.self)
        case .number: return DynamicGenerationSchema(type: Double.self)
        case .bool: return DynamicGenerationSchema(type: Bool.self)
        case .optional(let inner): return schema(inner)
        case .list(let item): return DynamicGenerationSchema(arrayOf: schema(item))
        case .choice(let name, let values):
            return named(shape, name) { name, _ in DynamicGenerationSchema(name: name, anyOf: values) }
        case .record(let name, let about, let fields):
            return named(shape, name) { name, forms in
                let properties = fields.map { forms.property($0.name, $0.about, $0.shape) }
                return DynamicGenerationSchema(name: name, description: about.isEmpty ? nil : about, properties: properties)
            }
        }
    }

    private mutating func named(_ shape: Shape, _ name: String, _ make: (String, inout Forms) -> DynamicGenerationSchema) -> DynamicGenerationSchema {
        if let known = names[shape] { return DynamicGenerationSchema(referenceTo: known) }
        // Two types can share a name, such as Letter.Kind and Email.Kind.
        let name = names.values.contains("T_\(name)") ? "T_\(name)_\(names.count)" : "T_\(name)"
        names[shape] = name
        let made = make(name, &self)
        dependencies.append(made)
        return DynamicGenerationSchema(referenceTo: name)
    }
}

extension Value {
    /// Apple's model has one kind of number, so 3 can come back as 3.0.
    func fitted(to shape: Shape) -> Value {
        switch (shape, self) {
        case (.optional(let inner), _): self == .null ? .null : fitted(to: inner)
        case (.integer, .number(let number)): Int(exactly: number).map(Value.int) ?? self
        case (.list(let item), .list(let values)): .list(values.map { $0.fitted(to: item) })
        case (.record(_, _, let fields), .record(let values)):
            .record(values.merging(fields.compactMap { field in values[field.name].map { (field.name, $0.fitted(to: field.shape)) } }) { $1 })
        default: self
        }
    }
}
#endif
