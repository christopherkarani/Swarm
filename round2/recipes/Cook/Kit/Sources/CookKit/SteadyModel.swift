import Swarm

/// A model that fails instead of pausing. Swarm keeps an answer for later when its model can't be used, and the chat waits for
/// it. In a kitchen "next" has to work anyway, so the agent goes on without the model.
public struct SteadyModel: Model {
    private let model: any Model
    public init(_ model: any Model) { self.model = model }

    public var reach: Reach { model.reach }
    public var price: Price? { model.price }
    public var holds: Int? { model.holds }
    public func tokens(in request: ModelRequest) async throws -> Int { try await model.tokens(in: request) }

    public func reply(to request: ModelRequest) async throws -> ModelReply {
        do {
            return try await model.reply(to: request)
        } catch ModelError.unavailable(let why, _) {
            throw ModelError.refused(why)
        } catch ModelError.misconfigured(let why) {
            throw ModelError.refused(why)
        }
    }
}
