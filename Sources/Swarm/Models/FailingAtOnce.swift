extension Model {
    /// The same model, but when it is busy, switched off or can't be reached, its step fails at once, and `attempt` can go on
    /// without it. Otherwise the run is saved and waits for the model, which is wrong for someone who is waiting for an answer.
    public func failingAtOnce() -> some Model { FailingAtOnce(model: self) }
}

private struct FailingAtOnce<Inner: Model>: Model {
    let model: Inner
    var reach: Reach { model.reach }
    var price: Price? { model.price }
    var holds: Int? { model.holds }
    func tokens(in request: ModelRequest) async throws -> Int { try await model.tokens(in: request) }
    func reply(to request: ModelRequest) async throws -> ModelReply { try await failing { try await model.reply(to: request) } }
    func reply(to request: ModelRequest, writing: @escaping @Sendable (String) -> Void) async throws -> ModelReply {
        try await failing { try await model.reply(to: request, writing: writing) }
    }

    private func failing(_ body: () async throws -> ModelReply) async throws -> ModelReply {
        do { return try await body() } catch ModelError.unavailable(let why, _) { throw ModelError.refused(why) } catch ModelError.misconfigured(let why) { throw ModelError.refused(why) }
    }
}
