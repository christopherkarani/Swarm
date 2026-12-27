import Foundation
import Swarm

// Compiled together with every other file in this folder. See scripts/ci/check-mistakes.sh.

@Generable struct Day { var title: String; var day: String; var place: String? }
@Generable struct Letter { var dates: [Day]; var summary: String; var pages: Int; var kind: Kind; var reply: String? }
@Generable enum Kind: String { case bill, card, letter }

let findClash = Tool<String, String>("find_clash", "What is on a day.", does: .reads, sends: .nowhere)
let addEvent = Tool<Day, Nothing>("add_event", "Adds an event.", does: .changes, sends: .nowhere)
let textSam = Tool<String, Nothing>("text_sam", "Texts Sam.", does: .changes, sends: .internet)
let today = Tool<Nothing, String>("today", "Today's date.", does: .reads, sends: .nowhere)
let sam = "Sam"
func lookUp(_ day: String) async throws -> String { day }
