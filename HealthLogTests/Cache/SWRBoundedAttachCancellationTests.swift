import Foundation
@testable import HealthLog
import Testing

/// **A cancelled bounded attach returns at once instead of spinning.**
///
/// The wait loop slept with `try?`. Once the waiting task was cancelled the
/// sleep returned immediately, the error was swallowed, and the loop ran hot
/// on one core until the 1.5 s bound expired (and then issued its own fetch
/// for a caller that had gone away).
@Suite("SWR: abgebrochenes Anhängen dreht nicht heiß")
struct SWRBoundedAttachCancellationTests {
    @Test("cancelling the waiter ends the attach well inside the bound, with a cancellation")
    func cancelledAttachReturnsPromptly() async throws {
        let winner = Task<any Sendable, Error> {
            try await Task.sleep(for: .seconds(30))
            return 0
        }
        defer { winner.cancel() }

        let started = ContinuousClock.now
        let waiter = Task {
            try await SWRCoordinator.attach(to: winner, within: .milliseconds(1500))
        }
        waiter.cancel()
        let result = await waiter.result
        let elapsed = ContinuousClock.now - started

        #expect(throws: CancellationError.self) { try result.get() }
        // The old loop returned only at the bound. Generous against a busy
        // simulator, still far below 1.5 s.
        #expect(elapsed < .milliseconds(500), "attach took \(elapsed)")
    }

    @Test("an uncancelled waiter still gets the winner's value")
    func uncancelledAttachStillLands() async throws {
        let winner = Task<any Sendable, Error> {
            try await Task.sleep(for: .milliseconds(50))
            return 42
        }
        let value = try await SWRCoordinator.attach(to: winner, within: .milliseconds(1500))
        #expect(value as? Int == 42)
    }
}
