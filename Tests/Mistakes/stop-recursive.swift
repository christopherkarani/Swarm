import Foundation
import Swarm

@Generable struct Node { var children: [Node] } // ERROR: which a model can't be asked for
