import Foundation

// The words an agent can use besides tools. They have no body of their own: `#Agent` reads them.

/// One reply from a model, in the type you ask for.
///
/// - Parameters:
///   - prompt: What you want. Keep private values out of it and pass them in `about`.
///   - about: The material to work on.
///   - type: What comes back.
///   - role: Which kind of model. The `World` decides which one that is.
///   - long: `.inPieces` reads material that is too long for the model in parts. Without it the step fails.
@discardableResult
public func ask<Output: Generable>(_ prompt: String, about: (some Generable)? = Nothing?.none, as type: Output.Type, by role: Role = .standard, long: Long? = nil) async throws -> Output { throw OnlyInAgent("ask") }

/// One reply from a model, as text.
@discardableResult
public func ask(_ prompt: String, about: (some Generable)? = Nothing?.none, by role: Role = .standard, long: Long? = nil) async throws -> String { throw OnlyInAgent("ask") }

/// Lets a model choose which tools to use until the goal is met, for at most `atMost` replies.
@discardableResult
public func pursue<Output: Generable>(
    _ goal: String, about: (some Generable)? = Nothing?.none, with tools: [any AnyTool], atMost: Int, as type: Output.Type, by role: Role = .standard
) async throws -> Output { throw OnlyInAgent("pursue") }

/// Lets a model choose which tools to use until the goal is met, and returns what it says at the end.
@discardableResult
public func pursue(
    _ goal: String, about: (some Generable)? = Nothing?.none, with tools: [any AnyTool], atMost: Int, by role: Role = .standard
) async throws -> String { throw OnlyInAgent("pursue") }

/// Answers a person in a chat. It works as ``pursue(_:about:with:atMost:by:)`` does, and the model also sees what was said before.
///
/// - Parameters:
///   - instructions: How to answer. Written by you, and never shown to the person.
///   - message: What the person just wrote: the input of the agent.
///   - knowing: Anything else the model should know, such as what is remembered about this person.
@discardableResult
public func reply(
    _ instructions: String, to message: Message, knowing: (some Generable)? = Nothing?.none, with tools: [any AnyTool] = [], atMost: Int = 8, by role: Role = .standard
) async throws -> String { throw OnlyInAgent("reply") }

/// Waits until a time. The run is saved meanwhile, and uses nothing.
///
/// A server carries on at the right time. A phone may not: there the run carries on when the app next runs.
public func wait(until date: Date) async throws { throw OnlyInAgent("wait") }
public func wait(days: Int) async throws { throw OnlyInAgent("wait") }
public func wait(hours: Int) async throws { throw OnlyInAgent("wait") }
public func wait(minutes: Int) async throws { throw OnlyInAgent("wait") }

/// Does the same steps for every item and returns the results in order.
///
/// To leave items out, say what comes back with `as:`, and return nil:
///
/// ```swift
/// let summaries = try await collect(pages, as: Summary.self) { page in
///     let summary = try await ask("Summarize this page.", about: page, as: Summary.self)
///     return summary.isUseful ? summary : nil
/// }
/// ```
@discardableResult
public func collect<Item: Generable, Result: Generable>(_ items: [Item], _ steps: (Item) async throws -> Result?) async throws -> [Result] { throw OnlyInAgent("collect") }

/// Does the same steps for every item and returns the results in order, without the ones that are nil.
@discardableResult
public func collect<Item: Generable, Result: Generable>(_ items: [Item], as type: Result.Type, _ steps: (Item) async throws -> Result?) async throws -> [Result] { throw OnlyInAgent("collect") }

/// Reworks a value up to `atMost` times. Return the new version, or nil to keep the one you have.
///
/// ```swift
/// let final = try await improve(draft, atMost: 3) { draft in
///     let review = try await ask("Is this clear?", about: draft, as: Review.self)
///     if review.isGood { return nil }
///     return try await ask("Fix this: \(review.problem)", about: draft)
/// }
/// ```
@discardableResult
public func improve<Thing: Generable>(_ value: Thing, atMost: Int, _ rework: (Thing) async throws -> Thing?) async throws -> Thing { throw OnlyInAgent("improve") }

/// Tries the first steps, and runs the second ones if a tool, a model or a `require` fails.
/// Changes the first steps already made stay made. A person's no isn't a failure: it ends the run.
///
/// `return` gives this value, and doesn't end the agent:
///
/// ```swift
/// let price = try await attempt { return try await getPrice(name) } otherwise: { return nil }
/// ```
@discardableResult
public func attempt<Output>(_ steps: () async throws -> Output, otherwise: () async throws -> Output) async throws -> Output { throw OnlyInAgent("attempt") }

/// Tries the first steps. The second ones may return nil.
@_disfavoredOverload // Without this, steps that already give an optional would give an optional of an optional.
@discardableResult
public func attempt<Output: Generable>(_ steps: () async throws -> Output, otherwise: () async throws -> Output?) async throws -> Output? { throw OnlyInAgent("attempt") }

/// Goes on only if the condition is true. Otherwise the run fails, or an `attempt` around it falls back.
public func require(_ condition: Bool, _ why: String = "") throws { throw OnlyInAgent("require") }

// MARK: Used by the code #Agent writes

public func __callee(_ tool: some AnyTool, _ name: String, _ file: String, line: Int) -> Callee { .tool(tool.contract) }
public func __callee(_ agent: some AnyAgent, _ name: String, _ file: String, line: Int) -> Callee { .agent(agent.blueprint) }

@available(*, unavailable, message: "This function can't be a step. If it does something outside, or waits for something, declare a Tool: let myTool = Tool<Input, Output>(\"my_tool\", \"What it does.\", does: .reads, sends: .nowhere), and put its code in World.providing(myTool). If it only works something out, make it an ordinary function without `async`, whose inputs and result are @Generable")
public func __callee<each Argument, Result>(_ function: (repeat each Argument) async throws -> Result, _ name: String, _ file: String, line: Int) -> Callee { fatalError() }

public func __contracts(_ tools: [any AnyTool]) -> [Contract] { tools.map(\.contract) }
public func __shape<T: Generable>(_ type: T.Type) -> Shape { T.shape }
public func __constant(_ value: some Generable) -> Expr { .literal((try? Value(encoding: value)) ?? .null) }
/// Stands in for an agent that has a mistake, so that the mistake is the only error.
public func __broken<Input, Output>() -> Agent<Input, Output> { fatalError("This agent has a compile error.") }
