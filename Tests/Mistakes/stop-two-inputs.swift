import Foundation
import Swarm

let agent = #Agent("a") { (a: String, b: String) in // ANYWHERE: conform to 'Generable'
    try await textSam(a)
}
