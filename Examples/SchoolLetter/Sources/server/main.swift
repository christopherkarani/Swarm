// A Linux server for the school letter agent, with Claude for the reading and Postgres for everything else.
//
//     swift run server run school_letter '"Trip on 31 January."'    start a run, as a web request would
//     swift run server work                                          carry runs on, until SIGTERM
//     swift run server questions | answer <question> yes             what a person has to decide
//
// Start as many `work` processes as you like, on as many machines as you like.
import Foundation
import Logging
import PostgresNIO
import SchoolLetter
import Swarm
import SwarmCommands
import SwarmServer

let environment = ProcessInfo.processInfo.environment
let password = environment["POSTGRES_PASSWORD"] ?? "swarm"
let database = PostgresClient(configuration: .init(
    host: environment["POSTGRES_HOST"] ?? "localhost", username: "swarm", password: password, database: "swarm", tls: .disable
))
Task { await database.run() }

let store = PostgresStore(database)
try await store.prepare()
try await database.query("CREATE TABLE IF NOT EXISTS school_events (key TEXT PRIMARY KEY, day TEXT NOT NULL, title TEXT NOT NULL)")
try await database.query("CREATE TABLE IF NOT EXISTS school_texts (key TEXT PRIMARY KEY, body TEXT NOT NULL)")

let claude = Claude(
    apiKey: environment["ANTHROPIC_API_KEY"] ?? "",
    url: URL(string: environment["CLAUDE_URL"] ?? "https://api.anthropic.com/v1/messages")!
)

// `context.key` is the same every time one change is tried, so the row can only be written once.
let world = World("server", models: [.standard: claude], store: store)
    .providing(findClash) { day in
        for try await title in try await database.query("SELECT title FROM school_events WHERE day = \(day) LIMIT 1").decode(String.self) {
            return title
        }
        return nil
    }
    .providing(addEvent) { date, context in
        try await database.query("INSERT INTO school_events VALUES (\(context.key), \(date.day), \(date.title)) ON CONFLICT DO NOTHING")
        return Nothing()
    }
    .providing(textSam) { text, context in
        // Your text message service goes here. This example only writes the message down.
        try await database.query("INSERT INTO school_texts VALUES (\(context.key), \(text)) ON CONFLICT DO NOTHING")
        return Nothing()
    }

if CommandLine.arguments.dropFirst().first == "work" {
    try await Worker(world, agents: [schoolLetter]).run()
    exit(0)
}
await Commands(world, agents: [schoolLetter]).main()
