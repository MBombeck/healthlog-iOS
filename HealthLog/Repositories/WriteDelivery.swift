import Foundation

/// What a write through the outbox came to.
///
/// ``OutboxQueue/writeAhead(_:now:send:)`` keeps the write on the phone and
/// throws the network error, so "it waits and goes out by itself" and "it was
/// refused" reached every store as the same `catch`. A store that did not ask
/// called a saved entry a failure, and each further tap on Save added another
/// one. Here the two are different cases, and a caller has to name both.
enum WriteDelivery<Value: Sendable>: Sendable {
    /// The server has it.
    case sent(Value)
    /// It is on this phone and goes out by itself. For the person this is
    /// saved: the form closes and the entry stands in the list.
    case queued

    /// Runs a repository write. Throws only what is not stored anywhere: a
    /// refusal, a cancellation, a queue that could not keep it.
    static func of(
        isolation _: isolated (any Actor)? = #isolation,
        _ write: () async throws -> Value
    ) async throws -> Self {
        do {
            return try await .sent(write())
        } catch let error as HLError where error.shouldPersistToOutbox {
            return .queued
        }
    }
}
