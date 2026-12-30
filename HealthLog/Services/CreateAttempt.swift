import Foundation

/// One new record on its way to the server, over every try a form makes.
///
/// An idempotency key covers one body: the server replays its answer only for
/// the same key with the same body and runs a changed one as a new request
/// (`src/lib/idempotency.ts`). So a form that keeps its key but sends what was
/// typed meanwhile files the record twice when only the first answer was
/// lost. A body whose fate is unknown therefore goes out again unchanged
/// first; ``filed`` then names what the server has, and the form sends the
/// rest as an edit. A refused body was not filed: the next one starts under a
/// key of its own.
@MainActor
final class CreateAttempt<Body: Equatable & Sendable> {
    private(set) var key = IdempotencyKey()
    /// Sent, and no answer said whether it was filed.
    private(set) var unanswered: Body?
    /// What the server filed.
    private(set) var filed: Body?

    /// Files `wanted`, or the earlier body should that one have landed.
    func send<Record: Sendable>(
        _ wanted: Body,
        _ post: (Body, IdempotencyKey) async throws -> Record
    ) async throws -> Record {
        if let earlier = unanswered, earlier != wanted {
            do {
                return try await deliver(earlier, post)
            } catch where Self.isRefusal(error) {
                // It was never filed; what is wanted now goes out by itself.
            }
        }
        return try await deliver(wanted, post)
    }

    private func deliver<Record: Sendable>(
        _ body: Body,
        _ post: (Body, IdempotencyKey) async throws -> Record
    ) async throws -> Record {
        unanswered = body
        do {
            let record = try await post(body, key)
            unanswered = nil
            filed = body
            return record
        } catch {
            if Self.isRefusal(error) {
                unanswered = nil
                key = IdempotencyKey()
            }
            throw error
        }
    }

    /// The server looked at this very body and did not take it. A sign-in, a
    /// rate limit, a server fault or a request still in flight says nothing
    /// about an earlier try of it.
    nonisolated static func isRefusal(_ error: Error) -> Bool {
        switch error as? HLError {
        case let .server(status, _, _): [400, 404, 413, 422].contains(status)
        case .refusedWithReason: true
        default: false
        }
    }
}
