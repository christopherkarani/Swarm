#if canImport(FoundationModels)
import Foundation
import FoundationModels
import Swarm

/// Tests on a real device, which write their results as JSON for a coding agent to read.
///
/// ```swift
/// .task {
///     await DeviceCheck.runIfAsked([
///         DeviceCheck("reads a letter") { try await world.start(schoolLetter, "Trip on 31 January 2027").status == .waiting },
///     ])
/// }
/// ```
///
/// Start the app with `--check`. The results are in `Documents/swarm-check.json`, on a Mac in `swarm-check.json` where
/// it was started.
public struct DeviceCheck: Sendable {
    let name: String
    let body: @Sendable () async throws -> Bool

    /// - Parameter body: Returns whether it went well. An error is written down as the reason.
    public init(_ name: String, _ body: @escaping @Sendable () async throws -> Bool) {
        self.name = name
        self.body = body
    }

    private struct Report: Codable {
        struct Result: Codable { var name: String, passed: Bool, problem: String?, seconds: Double }
        var system = ProcessInfo.processInfo.operatingSystemVersionString
        var model = OnDevice().problem ?? "ready"
        var modelHolds = SystemLanguageModel.default.contextSize
        var results: [Result] = []
        /// False means that the app died or hung in the check after the last one here.
        var finished = false
    }

    /// Returns false when the app was started without `--check`.
    @discardableResult
    public static func runIfAsked(_ checks: [DeviceCheck]) async -> Bool {
        guard ProcessInfo.processInfo.arguments.contains("--check") else { return false }
        #if os(macOS)
        let file = URL(fileURLWithPath: "swarm-check.json")
        #else
        let file = URL.documentsDirectory.appendingPathComponent("swarm-check.json")
        #endif
        var report = Report()
        func save() {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? encoder.encode(report).write(to: file, options: .atomic)
        }
        save()
        for check in checks {
            let start = Date()
            var result = Report.Result(name: check.name, passed: false, problem: nil, seconds: 0)
            do { result.passed = try await check.body() } catch { result.problem = "\(error)" }
            result.seconds = Date().timeIntervalSince(start)
            report.results.append(result)
            save()
        }
        report.finished = true
        save()
        print("SWARM CHECK FINISHED")
        return true
    }
}
#endif
