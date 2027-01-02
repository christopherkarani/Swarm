import Foundation
@testable import Swarm
@testable import SwarmCommands
import SwarmTesting
import Testing

@Suite struct CommandTests {
    private let log = ToolLog()
    private var commands: Commands {
        Commands(fakeWorld(log), agents: [schoolLetter], folder: FileManager.default.temporaryDirectory.appendingPathComponent("swarm-commands"))
    }

    private let script = #"{"replies":[{"dates":[{"title":"Trip","day":"Tue"}],"summary":"One"}],"tools":{"find_clash":["dentist"]}}"#

    @Test func checksAndDescribes() async {
        let (output, worked) = await commands.perform(["check"])
        #expect(worked)
        guard case .list(let reports) = output else { Issue.record("no list"); return }
        #expect(reports[0]["changes"] == ["add_event", "text_sam"])
        #expect(reports[0]["model replies"] == "1 to 1")
        #expect(await !commands.perform(["check", "nope"]).1)
    }

    @Test func aScriptedRunTouchesNothingAndCanBeExplained() async throws {
        let (run, worked) = await commands.perform(["run", "school_letter", #"{"text":"Dear all"}"#, "--scripted", script])
        #expect(worked && run["output"] == 1 && run["status"] == "done")
        #expect(await log.uses.isEmpty)
        let id = try #require(run["run"]?.text)
        let (why, _) = await commands.perform(["why", id])
        #expect(why["because"]?.json.contains("Read this school letter.") == true)
        let (same, _) = await commands.perform(["replay", id])
        #expect(same["isSame"] == true)
    }

    @Test func aCutOffRunCanBeFoundAndCarriedOn() async throws {
        let agent = #Agent("quiet") { (text: String) in return text }
        let world = World("test", models: [:])
        let commands = Commands(world, agents: [agent])
        let id = try await world.create(agent, "a", for: .owner)
        #expect(await commands.perform(["unfinished"]).0 == [.string(id)])
        #expect(await commands.perform(["resume", id]).0["output"] == "a")
        #expect(await commands.perform(["unfinished"]).0 == [])
    }

    @Test func mistakesSayWhatToDo() async {
        let (input, _) = await commands.perform(["run", "school_letter", "{}", "--scripted", script])
        #expect(input["problem"] == "`text` is missing")
        let (short, worked) = await commands.perform(["run", "school_letter", #"{"text":"x"}"#, "--scripted", "{}"])
        #expect(!worked)
        #expect(short["problem"]?.text.contains("The script has no reply left") == true)
    }

    @Test func replayShowsWhatAnEditChanges() async throws {
        let run = try await fakeWorld(log).startAnswering(.yes, schoolLetter, Photo(text: "…"))
        let quiet = #Agent("school_letter") { (photo: Photo) in
            let letter = try await ask("Read this school letter.", about: photo, as: Letter.self)
            for date in letter.dates { try await addEvent(NewEvent(title: date.title, day: date.day, note: nil)) }
            return letter.dates.count
        }
        let report = fakeWorld(log).replay(run.saved, with: quiet)
        #expect(!report.isSame && report.unknown == nil)
        #expect(report.outputNow == 2)
        #expect(report.changesGone.map(\.tool) == ["add_event", "text_sam"])
        #expect(report.changesNew.map(\.input) == [["title": "Trip", "day": "Tue", "note": nil]])
        let other = #Agent("school_letter") { (photo: Photo) in try await ask("Count the dates.", about: photo, as: Int.self) }
        #expect(fakeWorld(log).replay(run.saved, with: other).unknown == "The old run never asked a model this: Count the dates.")
    }

    @Test func speaksMCP() async throws {
        #expect(await commands.answer(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        let list = await commands.answer(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
        #expect(list?["result"]?.json.contains("swarm_replay") == true)
        let call: Value = ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "swarm_run_scripted", "arguments": [
            "agent": "school_letter", "input": ["text": "x"], "script": ["replies": [["dates": [], "summary": ""]]],
        ]]]
        let reply = await commands.answer(call.json)
        #expect(reply?["result"]?["isError"] == false)
        #expect(reply?["result"]?.json.contains("done") == true)
    }
}
