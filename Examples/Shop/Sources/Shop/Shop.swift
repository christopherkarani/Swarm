import Swarm

@Generable public struct Order {
    public var number: String
    public var status: String
    public var cents: Int
}

@Generable public struct Refund {
    public var order: String
    public var cents: Int
    /// Why, in the customer's words.
    public var reason: String
}

public let findOrder = Tool<String, Order?>("find_order", "Looks an order up by its number.", does: .reads, sends: .nowhere)
public let refund = Tool<Refund, Nothing>("refund", "Pays an order back. The owner has to agree.", does: .changes, sends: .nowhere)

/// Answers a shop's customers. The owner decides about every refund.
public let shopHelper = #Agent("shop_helper", "Answers a shop's customers.") { (message: Message) in
    return try await reply("""
    You work for a small shop. Help this customer in one or two sentences. Use only what the tools say, and never promise \
    a refund: ask for it with the tool, and say that the owner decides.
    """, to: message, with: [findOrder, refund], atMost: 6)
}
