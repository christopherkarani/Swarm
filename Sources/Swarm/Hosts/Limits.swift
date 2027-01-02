import Foundation

package struct Limits: Sendable {
    package var messagesPerDay: Int?
    package var dollarsPerMonth: Double?
}

/// Why a message wasn't taken.
public enum ChatLimit: Error, Sendable, Hashable, CustomStringConvertible {
    /// This person sent as many messages today as `World.limiting` allows.
    case messagesToday(Int)
    case budgetThisMonth

    public var description: String {
        switch self {
        case .messagesToday(let count): "You've sent \(count) messages today, which is the most this chat takes. It opens again tomorrow."
        case .budgetThisMonth: "This chat can't answer any more this month."
        }
    }
}

extension World {
    package var knowsPrices: Bool { models.values.allSatisfy { $0.price != nil } }

    /// The same calendar on every server.
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func key(_ unit: Calendar.Component, _ name: String) -> String {
        let parts = Self.calendar.dateComponents([.year, .month, .day], from: now())
        return "\(name) \(parts.year!)-\(parts.month!)" + (unit == .day ? "-\(parts.day!)" : "")
    }

    /// When the budget starts again, or nil if there is some left.
    func overBudget() async throws -> Date? {
        guard let most = limits.dollarsPerMonth else { return nil }
        guard try await chats.count(key(.month, "dollars"), adding: 0) >= most else { return nil }
        return Self.calendar.dateInterval(of: .month, for: now())!.end
    }

    func spend(_ reply: ModelReply, _ role: Role) async throws {
        guard limits.dollarsPerMonth != nil, let price = models[role]?.price else { return }
        _ = try await chats.count(key(.month, "dollars"), adding: price.dollars(reply))
    }

    /// Throws if this person may not send another message now.
    func allowMessage(from person: Person) async throws {
        if let most = limits.messagesPerDay, try await chats.count(key(.day, "messages \(person)"), adding: 0) >= Double(most) { throw ChatLimit.messagesToday(most) }
        if try await overBudget() != nil { throw ChatLimit.budgetThisMonth }
    }

    func countMessage(from person: Person) async throws {
        if limits.messagesPerDay != nil { _ = try await chats.count(key(.day, "messages \(person)"), adding: 1) }
    }
}
