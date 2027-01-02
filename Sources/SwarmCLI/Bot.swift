/// The files of a new Telegram bot.
func botFiles(_ name: String, _ dependency: String, _ identity: String, _ docs: String) -> [String: String] {
    let pages = docs.replacing("USING_SWARM.md", with: "docs/using")
    return [
        "Package.swift": """
        // swift-tools-version: 6.2
        import PackageDescription

        let package = Package(
            name: "\(name)",
            platforms: [.macOS("27.0"), .iOS("27.0")],
            products: [.library(name: "\(name)", targets: ["\(name)"])],
            dependencies: [
                \(dependency),
                .package(url: "https://github.com/vapor/postgres-nio.git", from: "1.27.0"),
            ],
            targets: [
                // The agent, its tools and the code behind them. The server and the tests share it.
                .target(name: "\(name)", dependencies: [.product(name: "Swarm", package: "\(identity)")]),
                // The server: Telegram, the database and the commands.
                .executableTarget(name: "bot", dependencies: [
                    "\(name)",
                    .product(name: "SwarmBots", package: "\(identity)"),
                    .product(name: "SwarmServer", package: "\(identity)"),
                    .product(name: "SwarmCommands", package: "\(identity)"),
                    .product(name: "PostgresNIO", package: "postgres-nio"),
                ]),
                .testTarget(name: "\(name)Tests", dependencies: [
                    "\(name)",
                    .product(name: "SwarmBots", package: "\(identity)"),
                    .product(name: "SwarmTesting", package: "\(identity)"),
                ]),
            ]
        )

        """,
        "Sources/\(name)/Agent.swift": """
        import Swarm

        @Generable public struct Order {
            public var number: String
            /// Such as "sent on 3 January".
            public var status: String
            /// What it cost, such as "20.00 EUR".
            public var cost: String
        }

        @Generable public struct Refund {
            /// The order's number.
            public var order: String
            /// Such as "20.00 EUR". The owner reads it like this.
            public var amount: String
        }

        public let findOrder = Tool<String, Order?>("find_order", "Looks an order up by its number.", does: .reads, sends: .nowhere)
        public let refund = Tool<Refund, Nothing>("refund", "Pays an order back.", does: .changes, sends: .nowhere)

        /// Answers a shop's customers. Refunds wait for the owner's yes.
        public let shopHelper = #Agent("shop_helper", "Answers a shop's customers.") { (message: Message) in
            return try await reply(\"""
            You answer customers of a small shop, in the language they write in. Be short and friendly. Look an order up \\
            before you say anything about it, and use only what the tools say.
            \""", to: message, with: [findOrder, refund], atMost: 6)
        }

        """,
        "Sources/\(name)/World.swift": """
        import Foundation
        import Swarm

        /// Everything the agent can reach. The server gives it a real model and a database, and a test neither.
        public func shopWorld(model: any Model, store: any RunStore = MemoryStore()) -> World {
            World("bot", models: [.standard: model], store: store)
                .limiting(messagesPerDay: 50, dollarsPerMonth: 20)
                .providing(findOrder) { number in
                    // Your shop's own system goes here. Until then there is one order, and no others.
                    number == "1182" ? Order(number: number, status: "sent", cost: "20.00 EUR") : nil
                }
                .requiring(refund) { refund, _ in
                    // Looked at before the owner is asked, and again before it is paid.
                    guard refund.order == "1182", let euros = Decimal(string: refund.amount.replacing(" EUR", with: "")), euros > 0, euros <= 20 else { throw Failure(problem: "No order with this number cost that much") }
                }
                .providing(refund) { refund, context in
                    // Your payment service goes here. Give it `context.key` as its idempotency key, and throw
                    // `OutcomeUnknown()` when you can't tell whether it was paid. When it is paid, return `Nothing()`.
                    note("Refund \\(refund.order): \\(refund.amount), key \\(context.key)")
                    throw Failure(problem: "No payment service is connected yet, so nothing was paid back")
                }
        }

        /// Writes to the log at once. `print` can lose its last lines when the process is stopped.
        @Sendable public func note(_ text: String) { FileHandle.standardError.write(Data("\\(text)\\n".utf8)) }

        """,
        "Sources/bot/main.swift": """
        // swift run bot                                          answer people on Telegram, until SIGTERM
        // swift run bot chat shop_helper "Where is order 1182?"  talk to the agent here
        // swift run bot help                                     everything else
        import Foundation
        import PostgresNIO
        import \(name)
        import Swarm
        import SwarmBots
        import SwarmCommands
        import SwarmServer

        let environment = ProcessInfo.processInfo.environment
        func need(_ name: String) -> String {
            if let value = environment[name], !value.isEmpty { return value }
            note("Set \\(name). README.md says where to get it.")
            exit(1)
        }

        // Postgres on a server, and files in .swarm on your own machine.
        let store: any RunStore
        if let host = environment["POSTGRES_HOST"] {
            let database = PostgresClient(configuration: .init(
                host: host, username: "swarm", password: need("POSTGRES_PASSWORD"), database: "swarm", tls: .disable
            ))
            Task { await database.run() }
            let postgres = PostgresStore(database)
            try await postgres.prepare()
            store = postgres
        } else {
            store = try FileStore(URL(fileURLWithPath: ".swarm/runs"))
        }

        let claude = Claude(
            apiKey: environment["ANTHROPIC_API_KEY"] ?? "",
            url: URL(string: environment["CLAUDE_URL"] ?? "https://api.anthropic.com/v1/messages")!
        )

        let world = shopWorld(model: claude, store: store)

        if CommandLine.arguments.count > 1 {
            await Commands(world, agents: [shopHelper]).main()
        } else {
            _ = need("ANTHROPIC_API_KEY")
            let telegram = Telegram(token: need("TELEGRAM_TOKEN"), url: URL(string: environment["TELEGRAM_URL"] ?? "https://api.telegram.org")!)
            // The owner decides about refunds. Write /id to the bot to find yours. Without an owner each customer would decide
            // about their own, so until there is one nobody can. Leave `owner:` out if your agent changes nothing.
            let owner = environment["OWNER"].flatMap { $0.isEmpty ? nil : Person($0) }
            if owner == nil { note("No OWNER is set, so refunds can't be decided") }
            try await Bots(world, on: [telegram], agent: shopHelper, owner: owner ?? "nobody").run()
            exit(0)
        }

        """,
        "Tests/\(name)Tests/BotTests.swift": """
        import \(name)
        import Swarm
        import SwarmBots
        import SwarmTesting
        import Testing

        /// The whole bot, without a token, a key or a network.
        @Test(.timeLimit(.minutes(1))) func theOwnerDecidesAboutARefund() async throws {
            let log = ToolLog(), telegram = TelegramStandIn()
            let model = Scripted { request in
                switch request.turns.count {
                case 0: .call(findOrder, "1182")
                case 1: .call(refund, Refund(order: "1182", amount: "20.00 EUR"))
                default: .answer("Your money is on its way.")
                }
            }
            let world = shopWorld(model: model).faking(refund, log)
            let bots = Bots(world, on: [Telegram(token: "1:test", transport: telegram.transport)], agent: shopHelper, owner: "telegram:1001")
            let running = Task { try await bots.run() }
            defer { running.cancel() }

            telegram.says("Order 1182 never came. I want my money back.", from: 555)
            try await telegram.waits(for: "Yes", to: 1001)
            #expect(await log.inputs(of: refund).isEmpty)
            telegram.taps("Yes", as: 1001)
            try await telegram.waits(for: "Your money is on its way.", to: 555)
            #expect(await log.inputs(of: refund).map(\\.amount) == ["20.00 EUR"])
        }

        """,
        "AGENTS.md": """
        # \(name)

        A Telegram bot, written with Swarm. **Read `\(docs)` before you change the agent, then
        `\(pages)/chats.md` and `\(pages)/bots.md`.** Each is one page. If a file isn't there
        yet, run `swift package resolve`.

        - `Sources/\(name)/Agent.swift`: the agent and its tools. `World.swift`: the code behind each tool, which the tests use too.
        - `Sources/bot/main.swift`: the server, with Telegram.
        - After every change: `swift build`, then `swift run bot check`, then `swift test`.
        - Every problem is printed with its line and what to write instead. Do that before trying something else.
        - Test what people see with `TelegramStandIn`. It needs no token and no key.
        - Never put a token or a key in a file that is committed. They go in `.env`.
        - When an answer is wrong: `swift run bot chats telegram:<id>`, then `swift run bot why <run>`. After a fix: `swift run bot replay <run>`.

        """,
        "README.md": """
        # \(name)

        A Telegram bot that answers a shop's customers. Refunds wait for the owner's yes.

        ## Put it on a server

        You need a Linux server with Docker, a Telegram token and a Claude key.

        1. In Telegram, write `/newbot` to @BotFather. It gives you the token.
        2. Get a key at https://platform.claude.com and set a spending limit there.
        3. Copy `.env.example` to `.env`, and fill in the token, the key and a database password.
        4. Run `docker compose up --build --detach`.
        5. Write `/id` to your bot. Put what it says in `.env` as `OWNER`, and run step 4 again.

        `docker compose logs --follow bot` shows what it does. Everything is kept in Postgres, so it can be stopped at any time.

        ## As the owner

        Questions about refunds come with buttons. `/chats` lists who wrote, and lets you answer someone yourself. `/done` gives
        the chat back to the bot. Anyone can write `/delete` to have everything about them deleted.

        """,
        ".env.example": "TELEGRAM_TOKEN=\nANTHROPIC_API_KEY=\nPOSTGRES_PASSWORD=\n# Such as telegram:1001. Write /id to the bot.\nOWNER=\n",
        "Dockerfile": """
        FROM swift:6.4-noble AS build
        WORKDIR /app
        COPY Package.swift ./
        COPY Sources Sources
        COPY Tests Tests
        RUN swift build --configuration release --product bot && cp "$(swift build --configuration release --show-bin-path)/bot" /bot

        FROM swift:6.4-noble-slim
        # For calls to Claude and Telegram.
        RUN apt-get update && apt-get install --yes --no-install-recommends ca-certificates libcurl4t64 && rm -rf /var/lib/apt/lists/*
        RUN useradd --system bot
        COPY --from=build /bot /usr/local/bin/bot
        USER bot
        ENTRYPOINT ["bot"]

        """,
        "compose.yaml": """
        services:
          bot:
            build: .
            env_file: .env
            environment:
              POSTGRES_HOST: db
            depends_on:
              db:
                condition: service_healthy
            restart: unless-stopped
            # Answers under way are saved first.
            stop_grace_period: 30s
          db:
            image: postgres:17-alpine
            environment:
              POSTGRES_USER: swarm
              POSTGRES_DB: swarm
              POSTGRES_PASSWORD: ${POSTGRES_PASSWORD:?Set it in .env}
            volumes:
              - data:/var/lib/postgresql/data
            healthcheck:
              test: ["CMD-SHELL", "pg_isready --username swarm"]
              interval: 3s
              retries: 20
            restart: unless-stopped
        volumes:
          data:

        """,
        ".dockerignore": ".build/\n.swarm/\n.env\n",
        ".gitignore": ".build/\n.swarm/\n.env\nPackage.resolved\n",
    ]
}
