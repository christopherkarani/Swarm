import Foundation

/// The code of the ordinary functions that agents call.
///
/// A saved run names a function by its file and name. The code is found here, where `#Agent` puts it when the
/// agent is first used in a process. That is why a `Worker` needs to be given its agents.
enum Functions {
    typealias Code = @Sendable (Value) throws -> Value
    private static let all = Locked<[String: Code]>([:])

    static func add(_ name: String, _ file: String, _ code: @escaping Code) { all.with { $0["\(file) \(name)"] = code } }
    static func find(_ call: Call) -> Code? { all.with { $0["\(call.about) \(call.tool)"] } }
}

/// An ordinary function used as a step. Several values are saved as a list.
public func __callee<each Argument: Generable, Result: Generable>(
    _ function: @escaping @Sendable (repeat each Argument) throws -> Result, _ name: String, _ file: String, line: Int
) -> Callee {
    var shapes: [Shape] = []
    repeat shapes.append((each Argument).shape)
    let takes = shapes.count == 1 ? shapes[0] : .list(.nothing)
    let contract = Contract(name: name, about: file, does: .calculates, sends: .nowhere, resultMayReach: nil, afterCrash: nil, takes: takes, gives: Result.shape)
    let count = shapes.count
    Functions.add(name, file) { input in
        var inputs = [input]
        if count != 1 { if case .list(let several) = input { inputs = several } else { inputs = [] } }
        var index = 0
        func value<T: Generable>(_ type: T.Type) throws -> T {
            defer { index += 1 }
            guard inputs.indices.contains(index) else { throw Failure(problem: "\(name) needs \(count) values, and got \(inputs.count)") }
            return try inputs[index].decoded(as: type)
        }
        return try Value(encoding: function(repeat value((each Argument).self)))
    }
    return .tool(contract)
}
