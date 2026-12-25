#if SWARM_INTEGRATIONS
import Foundation
@testable import Swarm
import Testing

@Suite("Web store opening", .timeLimit(.minutes(1)))
struct WebStoreOpeningTests {
    @Test("a store another process has open fails with its path instead of waiting forever")
    func busyStoreFailsWithPath() async throws {
        let configuration = makeConfiguration()
        defer { try? FileManager.default.removeItem(at: configuration.storeURL) }
        // A lock belongs to the open file, so a second open in this process
        // conflicts the way one in another process does.
        var other: WaxWebArtifactStore? = try await WaxWebArtifactStore(configuration: configuration)

        await expectBusy(configuration)

        withExtendedLifetime(other) {}
        other = nil
        _ = try await WaxWebArtifactStore(configuration: configuration)
    }

    @Test("a store that an earlier version has open fails too")
    func busyIndexFails() async throws {
        let configuration = makeConfiguration()
        defer { try? FileManager.default.removeItem(at: configuration.storeURL) }
        try FileManager.default.createDirectory(at: configuration.storeURL, withIntermediateDirectories: true)
        let index = try await WebStoreLock.acquire(
            at: configuration.storeURL.appendingPathComponent("web-index.wax"),
            storeURL: configuration.storeURL,
            timeout: .zero
        )

        await expectBusy(configuration)
        withExtendedLifetime(index) {}
    }

    @Test("concurrent first calls share one store, also when one is cancelled")
    func concurrentCallsShareOneStore() async throws {
        let configuration = makeConfiguration()
        defer { try? FileManager.default.removeItem(at: configuration.storeURL) }
        let gate = OpenGate()
        let runtime = WebToolRuntime { configuration in
            await gate.enter()
            try Task.checkCancellation()
            return try await WaxWebArtifactStore(configuration: configuration)
        }

        let first = Task { try await runtime.store(for: configuration) }
        await gate.waitForEntry()
        let second = Task { try await runtime.store(for: configuration) }
        first.cancel()
        // Lets the second call reach the runtime while the first is still opening.
        try await Task.sleep(for: .milliseconds(50))
        await gate.open()

        let shared = try await second.value
        #expect(try await first.value === shared)
        #expect(try await runtime.store(for: configuration) === shared)
        #expect(await gate.entries == 1)
    }

    @Test("a failed open is tried again on the next call")
    func failedOpenIsNotCached() async throws {
        let configuration = makeConfiguration()
        defer { try? FileManager.default.removeItem(at: configuration.storeURL) }
        var other: WaxWebArtifactStore? = try await WaxWebArtifactStore(configuration: configuration)
        let runtime = WebToolRuntime {
            try await WaxWebArtifactStore(configuration: $0, lockTimeout: .milliseconds(100))
        }

        await #expect(throws: AgentError.self) {
            _ = try await runtime.store(for: configuration)
        }

        withExtendedLifetime(other) {}
        other = nil
        // Wax gives up its lock shortly after the store is gone.
        try await Task.sleep(for: .milliseconds(200))
        _ = try await runtime.store(for: configuration)
    }

    private func expectBusy(_ configuration: WebSearchTool.Configuration) async {
        let error = await #expect(throws: AgentError.self) {
            _ = try await WaxWebArtifactStore(configuration: configuration, lockTimeout: .milliseconds(100))
        }
        guard case let .toolFailure(_, message?, _)? = error else {
            Issue.record("Expected a tool failure, got \(String(describing: error))")
            return
        }
        #expect(message.contains(configuration.storeURL.path))
        #expect(message.contains("in use by another process"))
    }

    private func makeConfiguration() -> WebSearchTool.Configuration {
        WebSearchTool.Configuration(
            storeURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("swarm-web-store-opening-\(UUID().uuidString)", isDirectory: true)
        )
    }
}

/// Holds every caller of `enter()` until `open()`.
private actor OpenGate {
    private(set) var entries = 0
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var entryWaiters: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        entries += 1
        entryWaiters.forEach { $0.resume() }
        entryWaiters = []
        if !isOpen {
            await withCheckedContinuation { waiters.append($0) }
        }
    }

    func waitForEntry() async {
        if entries == 0 {
            await withCheckedContinuation { entryWaiters.append($0) }
        }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}
#endif
