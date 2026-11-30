import Foundation
@testable import HealthLog
import Testing

/// Build 271 was killed by RunningBoard (`0xdead10cc`)
/// while a HealthKit observer wake persisted a retry row into the outbox store
/// in the shared app-group container: a SQLite lock held while suspending.
/// Every outbox write now runs under a background-execution lease; when the
/// system grants none, the write is refused (the caller already treats that as
/// "not persisted" and holds its cursor) instead of gambling with the lock.
@Suite("OutboxQueue — background-execution lease around persistence")
struct OutboxQueueBackgroundLeaseTests {
    /// Records the lease name and whether the body ran,
    /// so a test can prove the write happens INSIDE the lease and never outside.
    final class RecordingLease: BackgroundExecutionLeasing, @unchecked Sendable {
        private let lock = NSLock()
        private let grants: Bool
        private var _names: [String] = []
        private var _bodiesRun = 0
        init(grants: Bool) {
            self.grants = grants
        }

        var names: [String] {
            lock.withLock { _names }
        }

        var bodiesRun: Int {
            lock.withLock { _bodiesRun }
        }

        func withLease<T: Sendable>(
            named name: String,
            _ body: @escaping @Sendable () async throws -> T
        ) async throws -> T? {
            lock.withLock { _names.append(name) }
            guard grants else { return nil }
            lock.withLock { _bodiesRun += 1 }
            return try await body()
        }
    }

    @Test("an enqueue writes inside a named lease")
    func enqueueWritesInsideTheLease() async throws {
        let lease = RecordingLease(grants: true)
        let queue = try OutboxQueue(inMemory: true, backgroundLease: lease)
        try await queue.enqueue(.init(kind: .createMeasurement, payload: Data("x".utf8)))
        #expect(lease.names == ["outbox.persist"])
        #expect(lease.bodiesRun == 1)
        let rows = await queue.snapshot
        #expect(rows.count == 1)
    }

    @Test("a refused lease persists nothing and throws")
    func refusedLeasePersistsNothingAndThrows() async throws {
        let lease = RecordingLease(grants: false)
        let queue = try OutboxQueue(inMemory: true, backgroundLease: lease)
        // The refusal is its own error type, not a
        // `HLError.unknown` string: a caller that wants to tell "no background
        // time" apart from a real write failure must be able to.
        await #expect(throws: OutboxQueue.WriteRefusal.noBackgroundExecutionTime) {
            try await queue.enqueue(.init(kind: .createMeasurement, payload: Data("x".utf8)))
        }
        #expect(lease.bodiesRun == 0)
        let rows = await queue.snapshot
        #expect(rows.isEmpty)
    }

    @Test("the default lease is unconditional, so every existing test path still writes")
    func defaultLeaseIsUnconditional() async throws {
        let queue = try OutboxQueue(inMemory: true)
        try await queue.enqueue(.init(kind: .takeMedication, payload: Data()))
        let rows = await queue.snapshot
        #expect(rows.count == 1)
    }

    @Test("every store write after the enqueue takes its own lease")
    func everyWriteTakesTheLease() async throws {
        let lease = RecordingLease(grants: true)
        let queue = try OutboxQueue(inMemory: true, backgroundLease: lease)
        let op = OutboxQueue.Operation(
            kind: .createMeasurement,
            payload: Data("x".utf8),
            clientEntityId: "optimistic-1"
        )
        try await queue.enqueue(op)

        try await queue.markDelivered(id: op.id)
        try await queue.incrementAttempts(id: op.id, lastError: "x")
        try await queue.touchAttempt(id: op.id, lastError: "x")
        _ = try await queue.applyEntityRemap(from: "optimistic-1", to: "srv-1")
        _ = try await queue.markDeadLetter(id: op.id)
        _ = try await queue.resubmitDeadLetter(id: op.id)
        _ = try await queue.markDeadLetters(maxAttempts: 0, minAge: 0)
        _ = try await queue.resetAttempts(ownedBy: "nobody")
        _ = try await queue.requeueRetriableRowsOverBudget(maxAttempts: 1)
        try await queue.remove(id: op.id)
        await queue.clearAll()

        #expect(lease.names == [
            "outbox.persist",
            "outbox.markDelivered",
            "outbox.incrementAttempts",
            "outbox.touchAttempt",
            "outbox.applyEntityRemap",
            "outbox.markDeadLetter",
            "outbox.resubmitDeadLetter",
            "outbox.markDeadLetters",
            "outbox.resetAttempts",
            "outbox.requeueOverBudget",
            "outbox.remove",
            "outbox.clearAll"
        ])
        #expect(lease.bodiesRun == lease.names.count)
    }

    @Test("a refused lease leaves the row as it was and says so")
    func refusedLeaseLeavesTheRowUntouched() async throws {
        // One grant: the enqueue. Everything after it is refused.
        let queue = try OutboxQueue(inMemory: true, backgroundLease: WAExhaustedLease(grants: 1))
        let op = OutboxQueue.Operation(kind: .createMeasurement, payload: Data("x".utf8))
        try await queue.enqueue(op)

        await #expect(throws: OutboxQueue.WriteRefusal.noBackgroundExecutionTime) {
            try await queue.markDelivered(id: op.id)
        }
        await #expect(throws: OutboxQueue.WriteRefusal.noBackgroundExecutionTime) {
            try await queue.incrementAttempts(id: op.id, lastError: "x")
        }
        // Reads take no lease, so this is the store's real answer.
        let rows = await queue.snapshot
        #expect(rows.count == 1)
        #expect(rows.first?.delivered == false)
        #expect(rows.first?.attempts == 0)

        // A removal is never refused: it also takes back rows a caller
        // reported as not saved, and those must not stay behind.
        try await queue.remove(id: op.id)
        #expect(await queue.snapshot.isEmpty)
    }

    @Test("the deferred open runs under a lease even when a read comes first")
    func deferredOpenTakesTheLease() async throws {
        let lease = RecordingLease(grants: true)
        let container = try OutboxStore.makeInMemory()
        let queue = OutboxQueue.deferred({ OutboxQueue.StoreHandle(container: container) }, backgroundLease: lease)
        #expect(await queue.isStoreOpen == false)
        _ = await queue.snapshot
        #expect(await queue.isStoreOpen)
        #expect(lease.names == ["outbox.open"])
    }

    @Test("the unconditional lease runs the body and returns its value")
    func unconditionalLeaseRunsTheBody() async throws {
        let value = try await UnconditionalBackgroundExecutionLease().withLease(named: "test") { 42 }
        #expect(value == 42)
    }
}
