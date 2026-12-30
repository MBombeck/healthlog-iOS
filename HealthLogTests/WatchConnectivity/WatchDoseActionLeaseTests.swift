import Foundation
@testable import HealthLog
import Testing

/// **#386 — the phone keeps running while it handles a tap of the wrist,
/// and says so when a tap is too old to be written.**
@MainActor
@Suite("Watch dose actions: time to run and old taps (#386)", .serialized)
struct WatchDoseActionLeaseTests {
    private final class RecordingLease: BackgroundExecutionLeasing, @unchecked Sendable {
        private let lock = NSLock()
        private var running = 0
        private var count = 0
        var grants = true
        var isRunning: Bool {
            lock.withLock { running > 0 }
        }

        var taken: Int {
            lock.withLock { count }
        }

        func withLease<T: Sendable>(named _: String, _ body: @escaping @Sendable () async throws -> T) async throws -> T? {
            lock.withLock { count += 1 }
            guard grants else { return nil }
            lock.withLock { running += 1 }
            defer { lock.withLock { running -= 1 } }
            return try await body()
        }
    }

    private func until(_ condition: () -> Bool) async {
        for _ in 0 ..< 200 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test("a dose is handled inside the lease, also when the system grants none", arguments: [true, false])
    func handledInLease(isGranted: Bool) async {
        let lease = RecordingLease()
        lease.grants = isGranted
        let coordinator = WatchSessionCoordinator(inbox: .ofOneTest())
        coordinator.executionLease = lease
        var ranInLease: [Bool] = []
        coordinator.onMarkIntake = { _, _, _, _ in
            ranInLease.append(lease.isRunning)
            return .saved
        }
        coordinator.receive(.markIntake(intakeId: "r-1", status: .taken, at: .now))
        await until { !ranInLease.isEmpty }
        #expect(ranInLease == [isGranted])
        #expect(lease.taken == 1)
    }

    @Test("a tap the time ran out for stays and is taken up again")
    func outOfTime() async throws {
        final class Expired: BackgroundExecutionLeasing {
            func withLease<T: Sendable>(named _: String, _ body: @escaping @Sendable () async throws -> T) async throws -> T? {
                let work = Task { try await body() }
                work.cancel()
                return try await work.value
            }
        }
        let action = WatchAction.markIntake(intakeId: "r-2", status: .taken, at: .now)
        var handled = 0
        let coordinator = WatchSessionCoordinator(inbox: .ofOneTest())
        coordinator.executionLease = Expired()
        coordinator.onMarkIntake = { _, _, _, _ in
            handled += 1
            return .failed
        }
        coordinator.receive(action)
        await until { handled == 1 }

        coordinator.executionLease = UnconditionalBackgroundExecutionLease()
        coordinator.onMarkIntake = { id, _, _, _ in
            if id == "r-2" { handled += 1 }
            return .saved
        }
        coordinator.takeUpUnanswered()
        await until { handled == 2 }
        #expect(handled == 2)
    }

    @Test("an old skip is taken out to be answered, an old take is still written")
    func oldTaps() {
        let suite = "watch-inbox-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let inbox = WatchActionInbox(suiteName: suite)
        let twoDaysAgo = Date.now.addingTimeInterval(-2 * 24 * 3600)
        let skip = WatchAction.markIntake(intakeId: "skip", status: .skipped, at: twoDaysAgo)
        let take = WatchAction.markIntake(intakeId: "take", status: .taken, at: twoDaysAgo)
        let ancient = WatchAction.markIntake(intakeId: "old", status: .taken, at: twoDaysAgo.addingTimeInterval(-60 * 24 * 3600))
        [skip, take, ancient].forEach(inbox.add)
        #expect(inbox.pending() == [take, ancient])
        #expect(inbox.removeExpired() == [skip])
        #expect(inbox.removeExpired().isEmpty, "told once")
        #expect(inbox.pending() == [take, ancient])
    }

    /// Both sides of a tap the phone did not handle for days. The phone gave
    /// it up after a week, and by then the wrist had forgotten it.
    @Test("a tap handled after eight days ends in the record or in a row on the wrist, never in silence", arguments: [
        (WatchIntakeStatus.taken, WatchAckOutcome.saved), (.taken, .failed), (.skipped, .failed)
    ])
    func eightDaysLater(status: WatchIntakeStatus, answer: WatchAckOutcome) {
        let suite = "watch-inbox-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let now = Date.now
        let tappedAt = now.addingTimeInterval(-8 * 24 * 3600)
        let dose = WatchSnapshot.Dose(
            id: "r-1", medicationName: "Lisinopril", doseText: "", scheduledAt: tappedAt, isTaken: false, isActionable: true,
            isInjection: false, medicationID: "m-1"
        )
        let action = WatchAction.markIntake(intakeId: dose.id, status: status, at: tappedAt)
        var wrist = WatchDoseTracker()
        wrist.record(
            doseID: dose.id, actionID: action.id, status: status, at: tappedAt, snoozeMinutes: 30, medicationID: "m-1",
            slot: tappedAt, dose: dose
        )
        let phone = WatchActionInbox(suiteName: suite)
        phone.add(action)
        // The wrist went on getting snapshots of later days meanwhile.
        for day in stride(from: 1.0, through: 8, by: 1) {
            wrist.reconcile(with: WatchSnapshot(
                doses: [], scheduledCount: 0, takenCount: 0, recentMoodScore: nil, signedIn: true,
                generatedAt: tappedAt.addingTimeInterval(day * 24 * 3600)
            ))
        }

        // A take is still handled, a skip is given up; either way the wrist hears of it.
        let isHandled = status == .taken
        #expect(phone.pending(now: now).map(\.id) == (isHandled ? [action.id] : []))
        #expect(phone.removeExpired(now: now).map(\.id) == (isHandled ? [] : [action.id]))
        #expect(wrist.unanswered(besides: []).map(\.id) == [dose.id])
        wrist.resolve(WatchAck(id: action.id, outcome: answer))
        #expect(wrist.unanswered(besides: []).isEmpty)
        #expect(wrist.notSaved(besides: []).map(\.id) == (answer == .failed ? [dose.id] : []))
    }

    @Test("the phone names the doses of earlier days it has in its record, and no other")
    func settledBefore() throws {
        let calendar = Calendar.current
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 9)))
        func slot(_ hour: Int, daysAgo: Int) -> Date {
            now.addingTimeInterval(TimeInterval(-daysAgo * 24 + hour - 9) * 3600)
        }
        func row(_ id: String, _ at: Date, _ status: IntakeStatus) -> MedicationIntake {
            MedicationIntake(id: "\(id)-\(at)", medicationId: id, scheduledAt: at, status: status)
        }
        let rows = [
            row("a", slot(20, daysAgo: 1), .taken), row("b", slot(20, daysAgo: 1), .pending), row("c", slot(20, daysAgo: 2), .skipped),
            row("d", slot(8, daysAgo: 0), .taken), row("e", slot(8, daysAgo: 20), .taken)
        ]
        let ledger = [
            ResolvedDose(medicationId: "c", slotAt: slot(20, daysAgo: 2), outcome: .taken),
            ResolvedDose(medicationId: "f", slotAt: slot(8, daysAgo: 1), outcome: .taken, awaitsUpload: true)
        ]
        let settled = try #require(WatchSnapshot.settledBefore(rows: rows, ledger: ledger, now: now, calendar: calendar))
        #expect(settled.map(\.dose.medicationID) == ["c", "a"] && settled.allSatisfy(\.isTaken))
        #expect(WatchSnapshot.settledBefore(rows: [rows[1]], ledger: [], now: now, calendar: calendar) == nil)
        // It travels, and an older snapshot without it still reads.
        let sent = WatchSnapshotExtras(settledBefore: settled)
        #expect(try JSONDecoder().decode(WatchSnapshotExtras.self, from: JSONEncoder().encode(sent)) == sent)
        #expect(try JSONDecoder().decode(WatchSnapshotExtras.self, from: Data("{}".utf8)).settledBefore == nil)
    }
}

extension WatchActionInbox {
    /// An inbox no suite beside this one takes from or clears: a sign-out in
    /// another test emptied the shared one.
    static func ofOneTest() -> WatchActionInbox {
        WatchActionInbox(suiteName: "watch-inbox-\(UUID().uuidString)")
    }
}
