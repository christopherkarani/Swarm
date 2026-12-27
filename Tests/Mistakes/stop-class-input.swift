import Foundation
import Swarm

final class Box {}
let agent = #Agent("a") { (box: Box) in // ANYWHERE: conform to 'Generable'
    try await textSam("hi")
}
