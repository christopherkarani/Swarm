/// The files of a new WhatsApp bot, which can also answer the phone. It is the Telegram one with another way in.
func whatsAppFiles(_ name: String, _ dependency: String, _ identity: String, _ docs: String) -> [String: String] {
    var files = botFiles(name, dependency, identity, docs)
    func change(_ file: String, _ changes: (String, String)...) {
        for (old, new) in changes {
            guard let text = files[file], text.contains(old) else { fatalError("The WhatsApp starter doesn't fit the Telegram one: “\(old)” in \(file)") }
            files[file] = text.replacing(old, with: new)
        }
    }
    change(
        "Sources/bot/main.swift",
        ("on Telegram, until SIGTERM", "on WhatsApp, until SIGTERM"),
        ("""
            let telegram = Telegram(token: need("TELEGRAM_TOKEN"), url: URL(string: environment["TELEGRAM_URL"] ?? "https://api.telegram.org")!)

        """, """
            let whatsapp = WhatsApp(
                token: need("WHATSAPP_TOKEN"), number: need("WHATSAPP_NUMBER_ID"), appSecret: need("WHATSAPP_APP_SECRET"), verifyToken: need("WHATSAPP_VERIFY_TOKEN"),
                template: environment["WHATSAPP_TEMPLATE"].flatMap { $0.isEmpty ? nil : (name: $0, language: environment["WHATSAPP_TEMPLATE_LANGUAGE"] ?? "en") },
                url: URL(string: environment["WHATSAPP_URL"] ?? "https://graph.facebook.com/v26.0")!
            )
            // Answers calls too, once OpenAI's key and webhook secret are set.
            var phone: Phone?
            if let key = environment["OPENAI_API_KEY"], !key.isEmpty {
                phone = Phone(openAIKey: key, webhookSecret: need("OPENAI_WEBHOOK_SECRET"), about: "You answer the phone of a small shop. Greet the caller and ask how you can help.")
            }

        """),
        ("try await Bots(world, on: [telegram], agent: shopHelper, owner: owner ?? \"nobody\").run()",
         "try await Bots(world, on: [whatsapp], agent: shopHelper, owner: owner ?? \"nobody\", phone: phone, port: Int(environment[\"PORT\"] ?? \"\") ?? 8080).run()")
    )
    change(
        "Tests/\(name)Tests/BotTests.swift",
        ("telegram = TelegramStandIn()", "whatsapp = WhatsAppStandIn(port: 18080)"),
        ("on: [Telegram(token: \"1:test\", transport: telegram.transport)], agent: shopHelper, owner: \"telegram:1001\")",
         "on: [messenger], agent: shopHelper, owner: \"whatsapp:254700000001\", port: 18080)"),
        ("    let bots = Bots(", "    let messenger = WhatsApp(token: \"t\", number: \"1\", appSecret: \"secret\", verifyToken: \"v\", transport: whatsapp.transport)\n    let bots = Bots("),
        ("    telegram.says(", "    // People can be written to after they wrote.\n    whatsapp.says(\"/id\", from: \"254700000001\")\n    try await whatsapp.waits(for: \"whatsapp:254700000001\", to: \"254700000001\")\n    whatsapp.says("),
        ("telegram.", "whatsapp."), ("555", "\"254700000002\""), ("1001", "\"254700000001\"")
    )
    change("Package.swift", ("The server: Telegram, the database and the commands", "The server: WhatsApp, the phone, the database and the commands"))
    change(
        "AGENTS.md", ("A Telegram bot", "A WhatsApp bot that can also answer the phone"), ("with Telegram.", "with WhatsApp and the phone."), ("TelegramStandIn", "WhatsAppStandIn"),
        ("telegram:<id>", "whatsapp:<id>")
    )
    files["README.md"] = """
    # \(name)

    A WhatsApp bot that answers a shop's customers. Refunds wait for the owner's yes. It can also answer the phone.

    ## Put it on a server

    You need a Linux server with Docker, a domain that points to it with ports 80 and 443 open, a WhatsApp Business account
    and a Claude key.

    1. At https://developers.facebook.com, make an app with WhatsApp in it and add your phone number. Note the phone number
       ID, and the app secret under Settings, Basic.
    2. In the business settings, make a system user for the app with the permission `whatsapp_business_messaging`, and a
       token for it.
    3. Get a key at https://platform.claude.com and set a spending limit there.
    4. Copy `.env.example` to `.env` and fill it in. `WHATSAPP_VERIFY_TOKEN` is any words of your own.
    5. Run `docker compose up --build --detach`. `https://<your domain>/health` says `ok` when it runs.
    6. In the Meta app, set the webhook to `https://<your domain>/whatsapp` with the same words as in `WHATSAPP_VERIFY_TOKEN`,
       and subscribe to `messages`.
    7. Write `/id` to your bot. Put what it says in `.env` as `OWNER`, and run step 5 again.

    `docker compose logs --follow bot` shows what it does. Everything is kept in Postgres, so it can be stopped at any time.

    ## Know before you start

    - WhatsApp takes a message for someone only within 24 hours of their last one. Have Meta approve a template without
      variables, such as "There is news for you. Reply to see it.", and put its name in `WHATSAPP_TEMPLATE`. Questions
      and answers wait until they write.
    - Since October 2026, answers cost money too: the first 1,000 a month are free, and then the price depends on the country.
      See https://developers.facebook.com/documentation/business-messaging/whatsapp/pricing. `limiting` counts only what the
      model costs.
    - Meta allows bots for a business's own customers, not general assistants.

    ## The phone

    1. At https://platform.openai.com, make a webhook to `https://<your domain>/phone` for `live.transport.incoming`. Put
       its secret and an API key in `.env`, and run step 5 again.
    2. Have your phone provider send calls over SIP to `sip:<OpenAI project ID>@sip.api.openai.com;transport=tls`.

    Callers hear an AI voice from OpenAI. Tell them so if your law asks for it. Changes they ask for go to the owner on
    WhatsApp. A caller's number can be forged, so don't let a tool tell secrets because of it.

    ## As the owner

    Questions about refunds come with buttons, and `/questions` shows the open ones again. `/chats` lists who wrote, and lets
    you answer someone yourself. `/done` gives the chat back to the bot. Anyone can write `/delete` to have everything about
    them deleted.

    """
    files[".env.example"] = """
    # Such as bot.example.com
    DOMAIN=
    WHATSAPP_TOKEN=
    WHATSAPP_NUMBER_ID=
    WHATSAPP_APP_SECRET=
    WHATSAPP_VERIFY_TOKEN=
    WHATSAPP_TEMPLATE=
    WHATSAPP_TEMPLATE_LANGUAGE=en
    ANTHROPIC_API_KEY=
    POSTGRES_PASSWORD=
    # Such as whatsapp:254700000001. Write /id to the bot.
    OWNER=
    # Only for phone calls.
    OPENAI_API_KEY=
    OPENAI_WEBHOOK_SECRET=

    """
    change("Dockerfile", ("Claude and Telegram", "Claude and WhatsApp"))
    change("compose.yaml", ("  db:\n    image", """
      # Gets the certificate by itself.
      web:
        image: caddy:2-alpine
        command: caddy reverse-proxy --from ${DOMAIN:?Set it in .env} --to bot:8080
        ports: ["80:80", "443:443"]
        volumes:
          - certificates:/data
        restart: unless-stopped
      db:
        image
    """), ("volumes:\n  data:\n", "volumes:\n  data:\n  certificates:\n"))
    return files
}
