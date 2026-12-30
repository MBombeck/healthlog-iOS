import Foundation
@testable import HealthLog
import SwiftData
import Synchronization
import Testing

/// **A dose the server could not write for a moment is not a refused dose.**
///
/// Up to server 1.50 a lock or a timeout on `intake/bulk` was a `200` with the
/// entry `skipped` and the error's text as its reason, kept for a day under the
/// `Idempotency-Key` header. The app dropped the dose.
@Suite("Bulk intake: only a known reason is a no", .serialized)
struct KeptDoseTests {
    static let owner = "account-m"
    static let slot = Date(timeIntervalSince1970: 1_798_182_000)
    static let lockTimeout = "Transaction API error: Unable to start a transaction in the given time."

    /// A server of the 1.50 line: an answer is kept under its header, a dose is
    /// known by the key in its entry.
    final class Server: APIClientProtocol, Sendable {
        enum Answer: Sendable {
            /// `200`, skipped for this reason, kept.
            case skipped(String?)
            case status(Int)
            case timeout
        }

        struct State {
            var script: [Answer] = []
            var always: Answer?
            var kept: [String: String] = [:]
            var sent: [(header: String, entry: String?)] = []
            var doses: Set<String> = []
            /// What went out: the slot and the moment of each dose.
            var slots: [String] = []
            /// A take entered elsewhere, as the dose history has it.
            var history: String?
            var asked = 0
        }

        let state = Mutex(State())

        init(_ script: [Answer] = [], always: Answer? = nil) {
            state.withLock {
                $0.script = script
                $0.always = always
            }
        }

        var headers: [String] {
            state.withLock { $0.sent.map(\.header) }
        }

        var entryKeys: Set<String?> {
            state.withLock { Set($0.sent.map(\.entry)) }
        }

        var doses: Int {
            state.withLock { $0.doses.count }
        }

        var slots: [String] {
            state.withLock { $0.slots }
        }

        var asked: Int {
            state.withLock { $0.asked }
        }

        func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
            if request.path.hasSuffix("/dose-history") {
                let rows = state.withLock { state in
                    state.asked += 1
                    return state.history ?? ""
                }
                let json = #"{"from":"2026-01-01T00:00:00Z","to":"2026-01-02T00:00:00Z","rows":[\#(rows)]}"#
                return try JSONDecoder.hlDefault.decode(T.self, from: Data(json.utf8))
            }
            guard request.path == "/api/medications/intake/bulk" else { throw HLError.server(status: 404, code: nil, message: "") }
            let body = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let sent = (body?["entries"] as? [[String: Any]])?.first
            let entry = sent?["idempotencyKey"] as? String
            let slot = [sent?["scheduledFor"], sent?["takenAt"]].map { $0 as? String ?? "-" }.joined(separator: " ")
            let answer = try state.withLock { state -> String in
                let header = request.idempotencyKey.raw
                state.sent.append((header, entry))
                state.slots.append(slot)
                if let kept = state.kept[header] { return kept }
                let next = state.script.isEmpty ? state.always : state.script.removeFirst()
                let result: String
                switch next {
                case let .skipped(reason):
                    let said = reason.map { #","reason":"\#($0)""# } ?? ""
                    result = #"{"entries":[{"index":0,"status":"skipped"\#(said)}]}"#
                case let .status(status): throw HLError.server(status: status, code: nil, message: "")
                case .timeout: throw HLError.network(.timeout)
                case nil:
                    let isNew = state.doses.insert(entry ?? UUID().uuidString).inserted
                    result = #"{"entries":[{"index":0,"status":"\#(isNew ? "inserted" : "duplicate")","id":"row-1"}]}"#
                }
                state.kept[header] = result
                return result
            }
            return try JSONDecoder.hlDefault.decode(T.self, from: Data(answer.utf8))
        }

        func sendVoid(_: APIRequest<EmptyPayload>) async throws {
            throw HLError.server(status: 404, code: nil, message: "")
        }

        func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
            throw HLError.unknown("not stubbed")
        }
    }

    struct World {
        let server: Server
        let outbox: OutboxQueue
        let repo: MedicationsRepository
        let ledger: ResolvedDoseLedger
        let replay: OutboxReplayService
        let told = Told()

        final class Told: Sendable {
            let doses = Mutex<[String?]>([])
            var times: Int {
                doses.withLock(\.count)
            }
        }

        init(_ server: Server, maxAttempts: Int = 8, store: ModelContainer? = nil) throws {
            self.server = server
            outbox = try WAFixture.queue(on: store ?? OutboxStore.makeInMemory(), owner: KeptDoseTests.owner)
            ledger = ResolvedDoseLedger(
                url: FileManager.default.temporaryDirectory.appendingPathComponent("kept-dose-\(UUID().uuidString).json")
            )
            repo = MedicationsRepository(api: server, outbox: outbox, ownDoseLedger: ledger)
            replay = OutboxReplayService(
                outbox: outbox,
                measurementsRepo: MeasurementsRepository(api: server, outbox: outbox),
                moodRepo: MoodRepository(api: server, outbox: outbox),
                medicationsRepo: repo,
                currentUserProvider: { KeptDoseTests.owner },
                maxAttempts: maxAttempts,
                attemptBackoff: 0
            )
            replay.setDoseUnsavedNotifier { [told] medicationId, _ in told.doses.withLock { $0.append(medicationId) } }
        }

        func take(key: String = "key-of-the-dose") async -> Error? {
            do {
                try await repo.recordFromReminder(
                    medicationId: "med-1", scheduledFor: KeptDoseTests.slot, status: .taken, takenAt: KeptDoseTests.slot,
                    idempotencyKey: IdempotencyKey(raw: key)
                )
                return nil
            } catch { return error }
        }

        var standsAsTaken: Bool {
            ledger.read().contains { $0.medicationId == "med-1" && $0.wasTaken }
        }
    }

    @Test("skipped for a moment: queued, sent again under a new header and the same key in the entry, one dose", arguments: [
        lockTimeout, "create_failed", nil
    ])
    func keptAndSentAgain(reason: String?) async throws {
        let world = try World(Server([.skipped(reason)]))
        let error = await world.take()
        #expect((error as? HLError)?.shouldPersistToOutbox == true, "queued, not refused")
        #expect(world.standsAsTaken)
        let row = try #require(await world.outbox.snapshot.first)
        // An undo looks for the row by this key.
        #expect(row.idempotencyKey == "key-of-the-dose")
        #expect(row.intakeMark?.writeKey == "key-of-the-dose")

        await world.replay.runOnce()
        #expect(world.server.headers.count == 2)
        #expect(Set(world.server.headers).count == 2, "the old header would get the kept answer for a day")
        #expect(world.server.entryKeys == ["key-of-the-dose"])
        #expect(world.server.doses == 1)
        #expect(await world.outbox.snapshot.isEmpty)
        #expect(await world.outbox.deadLetterCount == 0)
    }

    @Test("the new header is on disk before anything goes out with it, so a restart sends it once and under that header")
    func survivesRestart() async throws {
        let store = try OutboxStore.makeInMemory()
        let server = Server([.skipped(Self.lockTimeout)])
        _ = try await World(server, store: store).take()

        // Another queue over the same store: nothing that lived in memory is left.
        let after = try World(server, store: store)
        let row = try #require(await after.outbox.snapshot.first)
        let queued = try JSONDecoder.hlDefault.decode(OutboxQueue.Payloads.ReminderIntake.self, from: row.payload)
        let header = try #require(queued.headerKey)
        #expect(header != "key-of-the-dose" && queued.entry.idempotencyKey == "key-of-the-dose")
        await after.replay.runOnce()
        #expect(server.headers == ["key-of-the-dose", header])
        #expect(server.doses == 1)
    }

    @Test("a 500, a timeout: the header stays, so a write that landed is recognised", arguments: [true, false])
    func headerStays(isTimeout: Bool) async throws {
        let world = try World(Server([isTimeout ? .timeout : .status(500)]))
        _ = await world.take()
        await world.replay.runOnce()
        #expect(world.server.headers == ["key-of-the-dose", "key-of-the-dose"])
        #expect(world.server.doses == 1)
    }

    @Test("the app ended before the new header was stored, or an older build queued the row: the kept answer comes once more")
    func olderRow() async throws {
        let server = Server()
        server.state.withLock {
            $0.kept["key-of-the-dose"] = #"{"entries":[{"index":0,"status":"skipped","reason":"deadlock detected"}]}"#
        }
        let world = try World(server)
        try await world.outbox.enqueue(Self.queued(key: "key-of-the-dose"))
        await world.replay.runOnce()
        #expect(server.doses == 0)
        // The next pass reads the header back from the store.
        await world.replay.runOnce()
        #expect(server.headers.count == 2 && server.headers.last != "key-of-the-dose")
        #expect(server.doses == 1)
        #expect(await world.outbox.snapshot.isEmpty)
    }

    /// A row as 1.7.3 to 1.8.0 wrote it: the entry and nothing else.
    static func queued(key: String, entryKey: String? = "key-of-the-dose", attempts: Int = 0) throws -> OutboxQueue.Operation {
        let entry = MedicationsRepository.BulkIntakeEntry(
            medicationId: "med-1", scheduledFor: slot, takenAt: slot, skipped: false, idempotencyKey: entryKey
        )
        struct Old: Encodable { let entry: MedicationsRepository.BulkIntakeEntry }
        return try OutboxQueue.Operation(
            kind: .takeMedication, payload: JSONEncoder.hlDefault.encode(Old(entry: entry)), idempotencyKey: key,
            attempts: attempts, ownerUserID: owner
        )
    }

    @Test("an entry without a key of its own never gets a new header")
    func withoutEntryKey() async throws {
        let world = try World(Server([.skipped(Self.lockTimeout)]))
        try await world.outbox.enqueue(Self.queued(key: "header-only", entryKey: nil))
        await world.replay.runOnce()
        await world.replay.runOnce()
        #expect(world.server.headers == ["header-only", "header-only"])
    }

    @Test("a reason the server refuses with is final", arguments: [
        "medication_not_found", "intake_not_tracked", "idempotency_key_reused", "force_slot_invalid",
        "injection_site_not_allowed", "unstable_external_id", "deleted_in_healthlog", "unwritable"
    ])
    func finalReasons(reason: String) async throws {
        let world = try World(Server([.skipped(reason)]))
        let error = await world.take()
        #expect((error as? HLError)?.shouldPersistToOutbox == false)
        #expect(await world.outbox.snapshot.isEmpty)
        #expect(!world.standsAsTaken)
    }

    // MARK: - Given up

    @Test("out of retries: the dose is open again at once, told once, and named until it is sent again")
    func retriesSpent() async throws {
        let server = Server(always: .skipped("value too long for type character varying"))
        let world = try World(server, maxAttempts: 3)
        _ = await world.take()
        for _ in 0 ..< 2 {
            await world.replay.runOnce()
        }
        #expect(world.standsAsTaken)
        #expect(world.told.times == 0)

        await world.replay.runOnce()
        #expect(!world.standsAsTaken)
        #expect(world.told.times == 1)
        let unsaved = await world.outbox.unsentEntries(maxAttempts: 3)
        #expect(unsaved.map(\.content) == [.dose(medicationId: "med-1", at: Self.slot)])
        #expect(unsaved.first?.reason == .retriesSpent)

        // Nothing more goes out by itself, and nothing is said twice.
        let sends = server.headers.count
        await world.replay.runOnce()
        #expect(server.headers.count == sends)
        #expect(world.told.times == 1)

        server.state.withLock { $0.always = nil }
        try await world.outbox.resendUnsent(unsaved.map(\.id), maxAttempts: 3)
        await world.replay.runOnce()
        #expect(server.doses == 1)
        #expect(await world.outbox.unsentEntries(maxAttempts: 3).isEmpty)
    }

    @Test("refused while it waited: told, named, and gone only when discarded")
    func refusedLater() async throws {
        let world = try World(Server([.status(500), .skipped("medication_not_found")]))
        _ = await world.take()
        await world.replay.runOnce()
        #expect(world.told.times == 1)
        #expect(!world.standsAsTaken)
        let unsaved = await world.outbox.unsentEntries()
        #expect(unsaved.count == 1)
        #expect(unsaved.first?.reason == .refused(status: 422))
        let gone = try await world.outbox.discardUnsent(#require(unsaved.first).id)
        #expect(await world.outbox.unsentEntries().isEmpty)
        try await world.outbox.restore(gone)
        #expect(await world.outbox.unsentEntries() == unsaved, "the way back leaves it as it stood")
        let sends = world.server.headers.count
        await world.replay.runOnce()
        #expect(world.server.headers.count == sends, "and still nothing sends it")
        _ = try await world.outbox.discardUnsent(#require(unsaved.first).id)
        #expect(await world.outbox.unsentEntries().isEmpty)
        #expect(await world.outbox.deadLetterCount == 0)
    }

    @Test("sent again after a refusal the server still keeps: under a new header")
    func resendAfterRefusal() async throws {
        let world = try World(Server([.status(500), .skipped("medication_not_found")]))
        _ = await world.take()
        await world.replay.runOnce()
        try await world.outbox.resendUnsent(world.outbox.unsentEntries().map(\.id))
        await world.replay.runOnce()
        #expect(world.server.doses == 1)
        #expect(await world.outbox.unsentEntries().isEmpty)
    }

    @Test("refused outside the app the dose is kept for Home; inside, the page says so itself", arguments: [true, false])
    func refusedOutsideTheApp(isOutside: Bool) async throws {
        let world = try World(Server([.skipped("medication_not_found")]))
        let error = isOutside ? await SystemBudget.run { await world.take() } : await world.take()
        #expect((error as? HLError)?.shouldPersistToOutbox == false)
        #expect(await world.outbox.snapshot.isEmpty, "never sent again by itself")
        #expect(await world.outbox.unsentEntries().count == (isOutside ? 1 : 0))
    }

    @Test("the dose entered anew takes the given-up one with it; another dose does not")
    func enteredAnew() async throws {
        let world = try World(Server([.skipped("medication_not_found")]))
        _ = await SystemBudget.run { await world.take() }
        try await world.repo.recordFromReminder(
            medicationId: "med-1", scheduledFor: Self.slot.addingTimeInterval(12 * 3600), status: .taken
        )
        #expect(await world.outbox.unsentEntries().count == 1)
        #expect(await world.take(key: "key-of-the-second-try") == nil)
        #expect(await world.outbox.unsentEntries().isEmpty)
    }

    @Test("an older build left a dose out of retries standing as taken: open again on the first pass")
    func updatePath() async throws {
        let world = try World(Server())
        try await world.outbox.enqueue(Self.queued(key: "key-of-the-dose", attempts: 8))
        world.ledger.record(ResolvedDose(
            medicationId: "med-1", slotAt: Self.slot, takenAt: Self.slot, source: "IOS", outcome: .taken,
            origin: ResolvedDose.ownWriteOrigin, writeKey: "key-of-the-dose", awaitsUpload: true
        ))
        #expect(world.standsAsTaken)
        await world.replay.runOnce()
        #expect(!world.standsAsTaken)
        #expect(await world.outbox.unsentEntries().count == 1)
    }

    @Test("another account's dose is not shown, and \"later\" is no dose")
    func notShown() async throws {
        let world = try World(Server())
        var foreign = try Self.queued(key: "foreign", attempts: 8)
        foreign.ownerUserID = "someone-else"
        try await world.outbox.enqueue(foreign)
        var later = MedicationsRepository.IntakeUpdate(intakeId: "row", status: "snoozed", takenAt: Self.slot)
        later.dose = .init(medicationId: "med-1", slotAt: Self.slot)
        try await world.outbox.enqueue(.init(
            kind: .takeMedication, payload: JSONEncoder.hlDefault.encode(later), idempotencyKey: "later", attempts: 8,
            ownerUserID: Self.owner
        ))
        #expect(await world.outbox.unsentEntries().isEmpty)
    }
}

// MARK: - An old dose, sent again

extension KeptDoseTests {
    /// A dose of days ago that an older build gave up.
    private func oldDose(in world: World) async throws -> UnsentEntry {
        let taken = Self.slot.addingTimeInterval(-9 * 86400)
        let entry = MedicationsRepository.BulkIntakeEntry(
            medicationId: "med-1", scheduledFor: taken, takenAt: taken.addingTimeInterval(720), skipped: false, idempotencyKey: "old"
        )
        try await world.outbox.enqueue(.init(
            kind: .takeMedication, payload: JSONEncoder.hlDefault.encode(OutboxQueue.Payloads.ReminderIntake(entry: entry)),
            idempotencyKey: "old", createdAt: taken, attempts: 8, ownerUserID: Self.owner
        ))
        return try #require(await world.outbox.unsentEntries().first)
    }

    @Test("sent again it counts for its own slot, at the moment it was taken")
    func oldDoseKeepsItsTime() async throws {
        let world = try World(Server())
        let old = try await oldDose(in: world)
        try await world.outbox.resendUnsent([old.id])
        await world.replay.runOnce()
        // The moments as they went out, with or without fractions.
        #expect(world.server.slots.map { $0.replacingOccurrences(of: ".000Z", with: "Z") } == ["2026-12-16T07:00:00Z 2026-12-16T07:12:00Z"])
        #expect(world.server.doses == 1)
        #expect(await world.outbox.unsentEntries().isEmpty)
    }

    /// The page of the entries sends one, "send again" in the sync diagnosis
    /// all of them. Neither may write over a dose taken since.
    @Test(
        "taken since, on the web or by a pill box: nothing is written over it, and the person hears of it",
        arguments: [false, true], [false, true]
    )
    func oldDoseTakenSince(isSetAside: Bool, fromDiagnosis: Bool) async throws {
        let world = try World(Server())
        let old = try await oldDose(in: world)
        if isSetAside {
            let marker = "\(OutboxReplayService.unconfirmedPrefix)\(Int(old.at.timeIntervalSince1970))"
            try await world.outbox.markDeadLetter(id: old.id, lastError: marker)
        }
        world.server.state.withLock {
            $0.history = #"""
            {"kind":"slot","at":"2026-12-16T07:00:00Z","timeOfDay":"08:20","status":"taken_on_time",
            "intake":{"id":"row-9","takenAt":"2026-12-16T07:05:00Z","scheduledFor":"2026-12-16T07:00:00Z","skipped":false,"source":"WEB"}}
            """#
        }
        let heard = Mutex<[MedicationAlreadyTaken]>([])
        world.replay.setAlreadyTakenNotifier { already in heard.withLock { $0.append(already) } }
        if fromDiagnosis {
            #expect(try await world.outbox.rearmHeld() == 1)
        } else {
            try await world.outbox.resendUnsent([old.id])
        }
        await world.replay.runOnce()
        #expect(world.server.headers.isEmpty, "no write at all")
        let times = heard.withLock { $0.count }
        #expect(times == 1)
        #expect(await world.outbox.unsentEntries().isEmpty)
        #expect(await world.outbox.snapshot.isEmpty)
    }

    @Test("entered again on this phone and still waiting: the later one goes out, the old one does not")
    func oldDoseEnteredAnewOffline() async throws {
        let world = try World(Server([.status(500)]))
        _ = await SystemBudget.run { await world.take(key: "old") }
        let spent = try #require(await world.outbox.snapshot.first)
        for _ in 0 ..< 8 {
            try await world.outbox.incrementAttempts(id: spent.id, lastError: "HTTP 500")
        }
        let old = try #require(await world.outbox.unsentEntries().first)
        world.server.state.withLock { $0.script = [.status(500)] }
        _ = await world.take(key: "new")
        try await world.outbox.resendUnsent([old.id])
        world.server.state.withLock { $0.sent = [] }
        await world.replay.runOnce()
        #expect(world.server.entryKeys == ["new"])
        #expect(world.server.doses == 1)
    }

    @Test("a dose sent for the first time asks nothing")
    func firstSendAsksNothing() async throws {
        let world = try World(Server([.status(500)]))
        _ = await world.take()
        await world.replay.runOnce()
        #expect(world.server.asked == 0)
    }
}
