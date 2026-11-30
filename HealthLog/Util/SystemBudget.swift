import Foundation

/// **"This runs in the system's time budget."**
///
/// An App Intent (Siri, Shortcuts, a widget or Control button, a Live
/// Activity button, an alarm), a notification action and a Watch action run
/// when the system grants a few seconds, and the system cancels them when the
/// seconds are up. The person has acted by then: the tap on "Taken", the
/// spoken value, the mood. A write cancelled for the budget must therefore
/// stay queued, never vanish (``OutboxQueue/writeAhead(_:now:send:)``).
///
/// Whether a cancelled write is kept is a matter of who called, not of which
/// route the write takes: build 331 kept the row for the bulk take alone, one
/// of 74 write-ahead sites, so the same tap lost its dose on the extra-dose
/// route, and a mood, a reading or a blood pressure logged by intent was lost
/// on any route. The caller says it once, here, and every write below it
/// follows. Inside the app a cancelled task is the app's own decision (a
/// screen left, a sign-out), and its write goes with it as before.
///
/// A task-local, so it reaches every write the entry point awaits, through
/// actors and child tasks, and nothing outside that call tree.
public enum SystemBudget {
    @TaskLocal public static var isRunning = false

    /// Runs `operation` as work the system may cancel for its time budget.
    /// On the caller's actor, so nothing the entry point holds crosses over.
    public nonisolated(nonsending) static func run<Result>(
        _ operation: nonisolated(nonsending) () async throws -> Result
    ) async rethrows -> Result {
        try await $isRunning.withValue(true, operation: operation)
    }
}
