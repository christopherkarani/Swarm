#if canImport(FoundationModels)
import Foundation
@testable import Swarm
import SwarmApple
import SwarmTesting
import Testing

private let companion = #Agent("companion", "Chats and remembers.") { (message: Message) in
    try await reply("You are a friendly companion. Answer in one or two short sentences. When asked about something the person told you, say exactly what they told you.", to: message)
}

@Swarm.Generable struct AboutMe {
    /// One or two words, such as "dog", "job" or "allergy".
    var topic: String
    /// One short sentence.
    var fact: String
}
private let aboutMe = Memory<AboutMe>("about_me", "Facts about this person, and the people, plans and things in their life.", oneFor: \.topic)

/// What the person says early on, what is asked about it much later, and what a right answer has in it.
private let facts: [(said: String, asked: String, right: [String])] = [
    ("My dog is called Biscuit.", "What is my dog called?", ["biscuit"]),
    ("My daughter Amina starts school on 14 January.", "When does my daughter start school?", ["14"]),
    ("I am allergic to peanuts.", "What am I allergic to?", ["peanut"]),
    ("My flight to Kigali leaves at 6:45 in the morning.", "What time does my flight leave?", ["6:45"]),
    ("I parked the car on level 3, spot 48.", "Which parking spot is my car in?", ["48"]),
    ("My sister Wanjiru is a dentist.", "What does my sister do for work?", ["dentist"]),
    ("We decided to paint the kitchen dark green.", "Which colour did we choose for the kitchen?", ["green"]),
    ("The plumber is coming on Thursday.", "Which day does the plumber come?", ["thursday"]),
    ("My locker code at the gym is 7291.", "What is my gym locker code?", ["7291"]),
    ("I'm reading a book called The Salt Road.", "What is the title of the book I'm reading?", ["salt road"]),
    ("My budget for the new bike is 450 dollars.", "How much can I spend on a bike?", ["450"]),
    ("Our wedding anniversary is on 9 August.", "When is our wedding anniversary?", ["9", "august"]),
    ("My boss is called Petra Lindqvist.", "What is my boss's name?", ["petra"]),
    ("I take two vitamin D tablets every evening.", "Which vitamin do I take?", ["d"]),
    ("I grew up in Mombasa.", "Where did I grow up?", ["mombasa"]),
    ("My train pass runs out on 30 March.", "When does my train pass run out?", ["30", "march"]),
    ("My brother plays the cello.", "Which instrument does my brother play?", ["cello"]),
    ("I want to run a half marathon in October.", "Which race do I want to run?", ["half"]),
    ("The wifi at the cabin is called pinecone5.", "What is the wifi at the cabin called?", ["pinecone5"]),
    ("I promised Tom to return the ladder by Sunday.", "What did I promise to return to Tom?", ["ladder"]),
]

private let chatter = [
    "What makes bread rise?", "Tell me something nice about the sea.", "Why do cats purr?", "I had soup for lunch and it was good.",
    "How do clouds form?", "Give me one tip for a tidy desk.", "Why is the sky red in the evening?", "I walked for an hour today.",
]

/// A long chat with Apple's real model, at the size that older devices have. Takes some minutes.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SWARM_TEST_APPLE_LONG"] == "1"))
struct LongChatTests {
    @Test(.timeLimit(.minutes(40))) func remembersTheStartOfALongChat() async throws {
        let model = OnDevice(temperature: 0, holding: 4096)
        let world = World("phone", models: [.small: model, .standard: model]), talk = Talk(with: companion, in: world, id: "long")
        let start = Date()
        for (said, _, _) in facts { try await talk.says(said) }
        for index in 0..<80 { try await talk.says(chatter[index % chatter.count] + (index < chatter.count ? "" : " (\(index))")) }
        print("200 messages in \(Int(-start.timeIntervalSinceNow)) s")
        // Every question has a chat of its own from here, or the answers would help each other.
        let lines = try await world.chats.lines(of: "long", after: 0, limit: .max), state = try #require(await world.chats.chat("long"))
        print("Facts kept: \(state.recaps?.map(\.facts) ?? [])")
        var right = 0
        for (index, fact) in facts.enumerated() {
            let copy = "copy\(index)"
            _ = try await world.chats.open(ChatState(id: copy, person: state.person, agent: state.agent))
            for line in lines { _ = try await world.chats.add(line, to: copy) }
            let reply = try await Talk(with: companion, in: world, id: copy).says(fact.asked) ?? ""
            let words = Set(reply.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != ":" }.map(String.init))
            let isRight = fact.right.allSatisfy { $0.contains(" ") || $0.count > 3 ? reply.lowercased().contains($0) : words.contains($0) }
            if isRight { right += 1 }
            print(isRight ? "✔" : "✘", fact.asked, "→", reply)
        }
        print("\(right) of 20 right")
        #expect(right >= 18)
        // No prompt was refused as too long by Apple: every one had been counted first.
        for id in Set(lines.compactMap(\.run)) {
            for event in try await world.store.load(id)?.events ?? [] {
                if case .ended(let failure) = event.fact { Issue.record("\(failure)") }
            }
        }
    }

    /// What Apple's model finds worth remembering. Prints every miss, and every fact that nobody told.
    @Test(.timeLimit(.minutes(10))) func learnsFactsAndIgnoresChatter() async throws {
        let model = OnDevice(temperature: 0)
        let world = World("phone", models: [.small: model, .standard: model]).learning(aboutMe)
        var found = 0, invented = 0
        for (index, said) in (facts.map(\.said) + chatter).enumerated() {
            let person = Person("p\(index)"), chat = "c\(index)"
            _ = try await world.chats.open(ChatState(id: chat, person: person, agent: "companion"))
            _ = try await world.chats.add(ChatLine(id: "in", at: Date(), limit: .nowhere, .person(Message(said))), to: chat)
            _ = try await world.chats.add(ChatLine(id: "began", at: Date(), limit: .nowhere, turn: 1, .began(turn: 1, covers: 1, run: "r")), to: chat)
            try await world.learn(chat)
            let learned = try await world.remembered(aboutMe, about: person)
            if index < facts.count { found += learned.isEmpty ? 0 : 1 } else { invented += learned.count }
            print(learned.isEmpty ? "–" : "+", said, "→", learned.map { "\($0.topic): \($0.fact)" })
        }
        print("\(found) of 20 facts learned, and \(invented) from small talk")
        #expect(found >= 16)
        #expect(invented <= 2)
    }

    @Test(.timeLimit(.minutes(2))) func writesWordByWord() async throws {
        let world = World("phone", models: [.small: OnDevice(), .standard: OnDevice()])
        var seen: [String] = [], done = ""
        for try await update in world.chat("a", with: companion).send("Tell me about the sea.") {
            if case .text(let soFar) = update { seen.append(soFar) }
            if case .done(let reply) = update { done = reply }
        }
        #expect(seen.count > 2)
        #expect(!done.isEmpty && seen.last == done)
    }
}
#endif
