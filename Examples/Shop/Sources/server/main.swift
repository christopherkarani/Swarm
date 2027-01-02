// A Linux server that answers a shop's customers, with Claude and Postgres.
//
//     swift run server work                                       answer chats, until SIGTERM
//     swift run server chat shop_helper "Where is order 1182?"    talk to it
//     swift run server questions --person owner                   the refunds to decide
//     swift run server answer <question> yes --person owner
//     swift run server receive <chat> <message id> <text>         save a message, as a web hook would
import Foundation
import PostgresNIO
import Shop
import Swarm
import SwarmCommands
import SwarmServer

let environment = ProcessInfo.processInfo.environment
let database = PostgresClient(configuration: .init(
    host: environment["POSTGRES_HOST"] ?? "localhost", username: "swarm", password: environment["POSTGRES_PASSWORD"] ?? "swarm", database: "swarm", tls: .disable
))
Task { await database.run() }

let store = PostgresStore(database)
try await store.prepare()
try await database.query("CREATE TABLE IF NOT EXISTS shop_refunds (key TEXT PRIMARY KEY, number TEXT NOT NULL, cents BIGINT NOT NULL)")

let claude = Claude(apiKey: environment["ANTHROPIC_API_KEY"] ?? "", url: URL(string: environment["CLAUDE_URL"] ?? "https://api.anthropic.com/v1/messages")!)

let world = World("shop", models: [.standard: claude], store: store)
    .asking(refund, of: "owner")
    .limiting(messagesPerDay: 200, dollarsPerMonth: 50)
    .providing(findOrder) { number in number == "1182" ? Order(number: number, status: "sent", cents: 2000) : nil }
    .providing(refund) { refund, context in
        // The key is the same every time this one refund is tried, so it is paid once.
        try await database.query("INSERT INTO shop_refunds VALUES (\(context.key), \(refund.order), \(refund.cents)) ON CONFLICT DO NOTHING")
        return Nothing()
    }

let words = Array(CommandLine.arguments.dropFirst())
switch words.first {
case "work":
    try await Worker(world, agents: [shopHelper]).run()
    exit(0)
case "receive" where words.count == 4:
    try await world.receive(Message(words[3]), in: words[1], of: shopHelper, from: Person(words[1]), id: words[2])
    exit(0)
case "receive": // One `chat <tab> message id <tab> text` on each line.
    while let line = readLine() {
        let parts = line.split(separator: "\t").map(String.init)
        guard parts.count == 3 else { continue }
        try await world.receive(Message(parts[2]), in: parts[0], of: shopHelper, from: Person(parts[0]), id: parts[1])
        FileHandle.standardOutput.write(Data("\(parts[1])\n".utf8))
    }
    exit(0)
default:
    await Commands(world, agents: [shopHelper]).main()
}
