import BudgetKit
import Foundation
import Observation
import Swarm
import SwarmApple

/// The book as the screens show it, and the month they look at.
@Observable @MainActor final class BookModel {
    private(set) var book: Book?
    /// Why the last change or reading didn't work.
    var problem: String?
    /// Such as 2027-01.
    var month = Day.month(Date())

    func load() async {
        do {
            book = try await books.read()
        } catch {
            book = nil
            problem = Self.words(error)
        }
    }

    /// Returns whether it was saved.
    @discardableResult
    func change(_ body: @escaping @Sendable (inout Book) throws -> Void) async -> Bool {
        problem = await failure(changing: body)
        return problem == nil
    }

    /// For a sheet, which shows by itself why it didn't work.
    func failure(changing body: @escaping @Sendable (inout Book) throws -> Void) async -> String? {
        do {
            book = try await books.change(body)
            return nil
        } catch {
            return Self.words(error)
        }
    }

    private static func words(_ error: any Error) -> String { (error as? Failure)?.problem ?? error.localizedDescription }
}

extension LiveRun {
    /// Changes when the run asks or ends, for `onChange`.
    var stage: Int {
        switch phase {
        case .idle: 0
        case .working: 1
        case .asking: 2
        case .paused: 3
        case .done: 4
        case .declined: 5
        case .failed: 6
        }
    }

    /// While it works or waits for an answer, nothing else should be started.
    var isOpen: Bool { stage == 1 || stage == 2 }
}
