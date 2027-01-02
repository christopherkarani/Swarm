import Shop
import Swarm
import SwarmTesting
import Testing

@Test func theOwnerDecidesAboutRefunds() async throws {
    let log = ToolLog()
    let model = Scripted([.call(findOrder, "1182"), .call(refund, Refund(order: "1182", cents: 2000, reason: "Never came")), .answer("You get your money back.")])
    let world = World("test", models: [.standard: model])
        .faking(findOrder, log, returning: Order(number: "1182", status: "lost", cents: 2000)).faking(refund, log)
        .asking(refund, of: "owner")

    let talk = Talk(with: shopHelper, in: world)
    try await talk.says("Order 1182 never came. I want my money back.")
    #expect(talk.waitingFor(refund)?.cents == 2000)
    #expect(talk.asked == "owner")
    #expect(try await talk.answers(.yes) == "You get your money back.")
    #expect(await log.inputs(of: refund).count == 1)
}
