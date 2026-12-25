// ModelSettingsTests+Enums.swift
// SwarmTests
//
// Tests for ModelSettings supporting enums: ToolChoice, TruncationStrategy, Verbosity, CacheRetention.

import Foundation
@testable import Swarm
import Testing

// MARK: - ToolChoiceTests

@Suite("ToolChoice Tests")
struct ToolChoiceTests {
    @Test("ToolChoice survives a Codable round trip", arguments: [
        ToolChoice.auto, .none, .required, .specific(toolName: "search_tool"),
    ])
    func toolChoiceCodableRoundTrip(_ original: ToolChoice) throws {
        let encoded = try JSONEncoder().encode(original)
        #expect(try JSONDecoder().decode(ToolChoice.self, from: encoded) == original)
    }
}

// MARK: - TruncationStrategyTests

@Suite("TruncationStrategy Tests")
struct TruncationStrategyTests {
    @Test("TruncationStrategy auto case")
    func truncationStrategyAuto() {
        let strategy = TruncationStrategy.auto
        #expect(strategy == .auto)
        #expect(strategy.rawValue == "auto")
    }

    @Test("TruncationStrategy disabled case")
    func truncationStrategyDisabled() {
        let strategy = TruncationStrategy.disabled
        #expect(strategy == .disabled)
        #expect(strategy.rawValue == "disabled")
    }

    @Test("TruncationStrategy encoding and decoding")
    func truncationStrategyCodable() throws {
        for strategy in [TruncationStrategy.auto, .disabled] {
            let encoded = try JSONEncoder().encode(strategy)
            let decoded = try JSONDecoder().decode(TruncationStrategy.self, from: encoded)
            #expect(decoded == strategy)
        }
    }
}

// MARK: - VerbosityTests

@Suite("Verbosity Tests")
struct VerbosityTests {
    @Test("Verbosity low case")
    func verbosityLow() {
        let verbosity = Verbosity.low
        #expect(verbosity == .low)
        #expect(verbosity.rawValue == "low")
    }

    @Test("Verbosity medium case")
    func verbosityMedium() {
        let verbosity = Verbosity.medium
        #expect(verbosity == .medium)
        #expect(verbosity.rawValue == "medium")
    }

    @Test("Verbosity high case")
    func verbosityHigh() {
        let verbosity = Verbosity.high
        #expect(verbosity == .high)
        #expect(verbosity.rawValue == "high")
    }

    @Test("Verbosity encoding and decoding")
    func verbosityCodable() throws {
        for verbosity in [Verbosity.low, .medium, .high] {
            let encoded = try JSONEncoder().encode(verbosity)
            let decoded = try JSONDecoder().decode(Verbosity.self, from: encoded)
            #expect(decoded == verbosity)
        }
    }
}

// MARK: - CacheRetentionTests

@Suite("CacheRetention Tests")
struct CacheRetentionTests {
    @Test("CacheRetention inMemory case")
    func cacheRetentionInMemory() {
        let retention = CacheRetention.inMemory
        #expect(retention == .inMemory)
        #expect(retention.rawValue == "in_memory")
    }

    @Test("CacheRetention twentyFourHours case")
    func cacheRetentionTwentyFourHours() {
        let retention = CacheRetention.twentyFourHours
        #expect(retention == .twentyFourHours)
        #expect(retention.rawValue == "24h")
    }

    @Test("CacheRetention fiveMinutes case")
    func cacheRetentionFiveMinutes() {
        let retention = CacheRetention.fiveMinutes
        #expect(retention == .fiveMinutes)
        #expect(retention.rawValue == "5m")
    }

    @Test("CacheRetention encoding and decoding")
    func cacheRetentionCodable() throws {
        for retention in [CacheRetention.inMemory, .twentyFourHours, .fiveMinutes] {
            let encoded = try JSONEncoder().encode(retention)
            let decoded = try JSONDecoder().decode(CacheRetention.self, from: encoded)
            #expect(decoded == retention)
        }
    }
}
