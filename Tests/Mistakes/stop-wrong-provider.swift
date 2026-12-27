import Foundation
import Swarm

let world = World("w", models: [:]).providing(findClash) { (day: Int) in "x" } // SWIFT: 
