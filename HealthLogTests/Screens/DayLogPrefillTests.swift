import Foundation
@testable import HealthLog
import Testing

/// M1 — a failed day read is no empty day, and a late answer for the day
/// picked before never fills the day picked now.
@MainActor
@Suite("Day log prefill")
struct DayLogPrefillTests {
    private struct Boom: Error {}

    @Test("A read that throws leaves the form unable to save")
    func failedReadBlocksSave() async {
        let prefill = DayLogPrefill()
        let outcome: DayLogPrefill.Outcome<String> = await prefill.load(key: "2026-11-24") { throw Boom() }
        guard case .failed = outcome else {
            Issue.record("expected .failed")
            return
        }
        #expect(!prefill.canSave)
        #expect(!LogDaySheet.canSave(load: prefill.state, hasFever: false, feverText: ""))
    }

    @Test("An empty day and a found day both allow saving")
    func answeredReadAllowsSave() async {
        let prefill = DayLogPrefill()
        let empty: DayLogPrefill.Outcome<String> = await prefill.load(key: "a") { nil }
        guard case .empty = empty else {
            Issue.record("expected .empty")
            return
        }
        #expect(prefill.canSave)
        let found: DayLogPrefill.Outcome<String> = await prefill.load(key: "a") { "row" }
        guard case .row("row") = found else {
            Issue.record("expected the row")
            return
        }
        #expect(prefill.canSave)
    }

    @Test("The answer for day A that lands after day B was picked is dropped")
    func lateAnswerIsDropped() async {
        let prefill = DayLogPrefill()
        let gate = AsyncStream<Void>.makeStream()
        let started = AsyncStream<Void>.makeStream()
        // The task hands back only whether day A's answer was dropped, so no
        // non-Sendable outcome leaves the main actor.
        let first = Task { @MainActor () -> Bool in
            let outcome: DayLogPrefill.Outcome<String> = await prefill.load(key: "A") { () async throws -> String? in
                started.continuation.yield()
                for await _ in gate.stream {
                    break
                }
                return "day A"
            }
            guard case .superseded = outcome else { return false }
            return true
        }
        for await _ in started.stream {
            break
        }
        let second: DayLogPrefill.Outcome<String> = await prefill.load(key: "B") { "day B" }
        guard case .row("day B") = second else {
            Issue.record("expected day B")
            return
        }
        gate.continuation.yield()
        gate.continuation.finish()
        let dayAWasDropped = await first.value
        #expect(dayAWasDropped, "day A's answer must be dropped")
        #expect(prefill.canSave)
    }

    @Test("A fever switched on without a readable value does not save")
    func feverNeedsValue() {
        #expect(!LogDaySheet.canSave(load: .ready, hasFever: true, feverText: ""))
        #expect(!LogDaySheet.canSave(load: .ready, hasFever: true, feverText: "abc"))
        #expect(LogDaySheet.canSave(load: .ready, hasFever: true, feverText: "38,5"))
        #expect(LogDaySheet.canSave(load: .ready, hasFever: false, feverText: ""))
    }
}
