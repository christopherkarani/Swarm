// The same agent on a Mac, with Apple's model. Nothing leaves the machine except the text to Sam.
//
//     swift run mac run school_letter '"Year 4 go to the museum on 31 January 2027."'
//     swift run mac answer <question> yes
//
// The calendar is a file here. An app would use EventKit.
#if canImport(FoundationModels)
import Foundation
import SchoolLetter
import Swarm
import SwarmApple
import SwarmCommands

let folder = URL(fileURLWithPath: ".swarm")
let calendar = folder.appendingPathComponent("calendar.json"), texts = folder.appendingPathComponent("texts.json")

func read<Item: Decodable>(_ file: URL) -> [Item] { (try? JSONDecoder().decode([Item].self, from: Data(contentsOf: file))) ?? [] }
func add<Item: Codable>(_ item: Item, to file: URL) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try JSONEncoder().encode(read(file) + [item]).write(to: file, options: .atomic)
}

let model = OnDevice()
if let problem = model.problem { print(problem) }

let world = try World("mac", models: [.small: model, .standard: model], store: FileStore(folder.appendingPathComponent("runs")))
    .providing(findClash) { day in (read(calendar) as [SchoolDate]).first { $0.day == day }?.title }
    .providing(addEvent) { date in try add(date, to: calendar); return Nothing() }
    .providing(textSam) { text in try add(text, to: texts); return Nothing() }

await Commands(world, agents: [schoolLetter]).main()
#else
print("This part needs a Mac. On Linux, use `swift run server`.")
#endif
