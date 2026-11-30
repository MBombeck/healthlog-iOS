import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable file_length type_body_length

// Server 1.49.0 — dose freshness. A confirmation push carries `asOf`, the
// today read carries `HealthLog-As-Of`, and `outcome: "reopened"` says a slot
// is open again. Push and list are ordered on the server's clock; a push that
// arrives late never outvotes a list that already holds the later state.

@MainActor
@Suite("1.49.0 — dose freshness: reopened, asOf, HealthLog-As-Of", .serialized)
struct DoseFreshness149Tests {
    // MARK: - World

    private static let slot = Date(timeIntervalSince1970: 1_795_000_000)

    private nonisolated static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private static func push(outcome: String, asOf: Date?, slot: Date = slot, intakeId: String = "intake-1") -> [AnyHashable: Any] {
        var info: [AnyHashable: Any] = [
            "eventType": "MEDICATION_INTAKE_RECORDED", "medicationId": "med-1", "intakeId": intakeId,
            "slotInstant": iso(slot), "outcome": outcome
        ]
        if outcome == "taken" {
            info["takenAt"] = iso(slot.addingTimeInterval(120))
            info["takenVia"] = "WEB"
        }
        if let asOf { info["asOf"] = iso(asOf) }
        return info
    }

    private static func dose(_ outcome: String, asOf: Date?, receivedAt: Date) throws -> ResolvedDose {
        try #require(MedicationIntakeRecordedPush.parse(userInfo: push(outcome: outcome, asOf: asOf), now: receivedAt))
    }

    /// A ledger in a directory of its own (the entries, the list instant and
    /// the lock file); the returned URL is that directory.
    private func makeLedger() -> (ResolvedDoseLedger, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("freshness-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (ResolvedDoseLedger(url: directory.appendingPathComponent(ResolvedDoseLedger.filename)), directory)
    }

    private static func pending(at slot: Date = slot) -> MedicationIntake {
        MedicationIntake(
            id: "intake-1", medicationId: "med-1", scheduledAt: slot, status: .pending,
            doseState: ServerDoseState(state: "due", dueAt: slot, slotInstant: slot)
        )
    }

    private static func taken(at slot: Date = slot) -> MedicationIntake {
        MedicationIntake(
            id: "intake-1", medicationId: "med-1", scheduledAt: slot, takenAt: slot.addingTimeInterval(120), status: .taken,
            takenVia: "WEB", syncVersion: 4, doseState: ServerDoseState(state: "taken", dueAt: slot, slotInstant: slot)
        )
    }

    // MARK: - The push

    @Test("outcome reopened parses: no take, no source, the server's asOf to the millisecond")
    func parsesReopened() throws {
        let asOf = Date(timeIntervalSince1970: 1_795_000_300.250)
        let dose = try Self.dose("reopened", asOf: asOf, receivedAt: asOf.addingTimeInterval(4))
        #expect(dose.outcome == .reopened)
        #expect(dose.isReopened)
        #expect(!dose.wasTaken)
        #expect(dose.takenAt == nil)
        #expect(dose.source == nil)
        #expect(dose.intakeId == "intake-1")
        #expect(try abs(#require(dose.asOf).timeIntervalSince(asOf)) < 0.001)
    }

    @Test("a confirmation without asOf (a server before 1.49.0) parses as before")
    func parsesWithoutAsOf() throws {
        let dose = try Self.dose("taken", asOf: nil, receivedAt: .now)
        #expect(dose.asOf == nil)
        #expect(dose.wasTaken)
        #expect(dose.source == "WEB")
    }

    @Test("the capability key is the server's")
    func capabilityKey() {
        #expect(MedicationCapability.intakeReopened.rawValue == "medication.intake-reopened")
        #expect(MedicationCapabilities.flags(inFeatures: ["medication.intake-reopened", "x.unknown"]) == [.intakeReopened])
    }

    @Test("the relay bridge hands asOf and reopened to the parser")
    func bridgeCarriesAsOf() throws {
        let asOf = Self.slot.addingTimeInterval(600)
        let plaintext = RelayPlaintext(
            version: 1, type: RelayTemplate.intakeRecorded, id: "01J000000000000000000000AB",
            issuedAt: 0, expiresAt: 0,
            json: .object([
                "t": .string(RelayTemplate.intakeRecorded),
                "d": .object([
                    "medicationId": .string("med-1"), "intakeId": .string("intake-1"),
                    "slotInstant": .string(Self.iso(Self.slot)), "outcome": .string("reopened"),
                    "takenAt": .null, "takenVia": .null, "asOf": .string(Self.iso(asOf))
                ])
            ])
        )
        let info = try #require(RelayIntakeBridge.payload(from: plaintext))
        let dose = try #require(MedicationIntakeRecordedPush.parse(userInfo: info))
        #expect(dose.isReopened)
        #expect(try abs(#require(dose.asOf).timeIntervalSince(asOf)) < 0.001)
    }

    // MARK: - The ledger

    @Test("a reopening takes the slot's confirmation away: nothing resolves it any more")
    func reopeningRemovesTheEntry() throws {
        let (ledger, url) = makeLedger()
        defer { try? FileManager.default.removeItem(at: url) }
        let takenAsOf = Date.now.addingTimeInterval(-600)
        #expect(try ledger.record(Self.dose("taken", asOf: takenAsOf, receivedAt: takenAsOf)) == .recorded)
        #expect(ledger.contains(medicationId: "med-1", slotAt: Self.slot))

        let reopened = try Self.dose("reopened", asOf: takenAsOf.addingTimeInterval(60), receivedAt: .now)
        let outcome = ledger.record(reopened)
        #expect(outcome == .recorded)
        #expect(outcome.leavesSlotOpen(reopened), "the extension shows the neutral line and withdraws nothing")
        #expect(ledger.read().isEmpty, "widget, Siri, Live Activity and the planners read the slot as open")
        #expect(!ledger.contains(medicationId: "med-1", slotAt: Self.slot))
        #expect(ledger.read().resolvedTaken(medicationId: "med-1", slotAt: Self.slot) == nil)
        #expect(ledger.reopenings().count == 1)
    }

    @Test("a confirmation delivered after the reopening that undid it is not written")
    func lateConfirmationLosesToReopening() throws {
        let (ledger, url) = makeLedger()
        defer { try? FileManager.default.removeItem(at: url) }
        let takenAsOf = Date.now.addingTimeInterval(-600)
        try ledger.record(Self.dose("reopened", asOf: takenAsOf.addingTimeInterval(60), receivedAt: .now.addingTimeInterval(-5)))

        let late = try Self.dose("taken", asOf: takenAsOf, receivedAt: .now)
        let outcome = ledger.record(late)
        guard case let .superseded(by: newer) = outcome else {
            Issue.record("expected the late confirmation to be superseded, got \(outcome)")
            return
        }
        #expect(newer.isReopened)
        #expect(outcome.leavesSlotOpen(late), "no reminder is withdrawn for a dose that is open")
        #expect(ledger.read().isEmpty)
    }

    @Test("a take recorded after the reopening resolves the slot again and clears the note")
    func newerConfirmationWinsOverReopening() throws {
        let (ledger, url) = makeLedger()
        defer { try? FileManager.default.removeItem(at: url) }
        let base = Date.now.addingTimeInterval(-600)
        try ledger.record(Self.dose("reopened", asOf: base, receivedAt: base))
        let taken = try Self.dose("taken", asOf: base.addingTimeInterval(90), receivedAt: .now)
        let outcome = ledger.record(taken)
        #expect(outcome == .recorded)
        #expect(!outcome.leavesSlotOpen(taken))
        #expect(ledger.read().count == 1)
        #expect(ledger.reopenings().isEmpty)
    }

    @Test("a reopening leaves an own write that still waits in the outbox")
    func reopeningKeepsOwnWriteInOutbox() throws {
        let (ledger, url) = makeLedger()
        defer { try? FileManager.default.removeItem(at: url) }
        ledger.record(ResolvedDose(
            medicationId: "med-1", slotAt: Self.slot, takenAt: .now, source: "IOS", intakeId: "intake-1", outcome: .taken,
            origin: ResolvedDose.ownWriteOrigin, writeKey: "key-1", awaitsUpload: true
        ))
        try ledger.record(Self.dose("reopened", asOf: .now, receivedAt: .now))
        #expect(ledger.read().map(\.writeKey) == ["key-1"], "the server has not seen this take, so it cannot have undone it")
    }

    @Test("an own take after a reopening clears the note")
    func ownWriteClearsReopening() throws {
        let (ledger, url) = makeLedger()
        defer { try? FileManager.default.removeItem(at: url) }
        try ledger.record(Self.dose("reopened", asOf: .now.addingTimeInterval(-60), receivedAt: .now.addingTimeInterval(-60)))
        ledger.record(ResolvedDose(
            medicationId: "med-1", slotAt: Self.slot, takenAt: .now, source: "IOS", outcome: .taken,
            origin: ResolvedDose.ownWriteOrigin, writeKey: "key-2"
        ))
        #expect(ledger.reopenings().isEmpty)
        #expect(ledger.read().count == 1)
    }

    @Test("the cut after a fresh list runs on the server's clock, not on the time the push was received")
    func pruneAgainstServerTime() throws {
        let (ledger, url) = makeLedger()
        defer { try? FileManager.default.removeItem(at: url) }
        let listAsOf = Date.now.addingTimeInterval(-100)
        // Recorded by the server before the list was read, delivered after it.
        let late = ResolvedDose(
            medicationId: "med-1", slotAt: Self.slot, recordedAt: .now, outcome: .taken, asOf: listAsOf.addingTimeInterval(-30)
        )
        // Recorded by the server after the list was read; this phone got it
        // long before the answer came in (a slow request).
        let newer = ResolvedDose(
            medicationId: "med-2", slotAt: Self.slot, recordedAt: Date.now.addingTimeInterval(-90), outcome: .taken,
            asOf: listAsOf.addingTimeInterval(5)
        )
        // No asOf (an older server, an own write that landed): local time decides.
        let local = ResolvedDose(medicationId: "med-3", slotAt: Self.slot, recordedAt: Date.now.addingTimeInterval(-90))
        for dose in [late, newer, local] {
            ledger.record(dose)
        }

        let dropped = ledger.prune(recordedBefore: Date.now.addingTimeInterval(-15), listAsOf: listAsOf)
        #expect(dropped == 2)
        #expect(ledger.read().map(\.medicationId) == ["med-2"])
        #expect(try abs(#require(ledger.listAsOf).timeIntervalSince(listAsOf)) < 0.001)
        // The instant only moves forward.
        ledger.prune(recordedBefore: .distantPast, listAsOf: listAsOf.addingTimeInterval(-50))
        #expect(try abs(#require(ledger.listAsOf).timeIntervalSince(listAsOf)) < 0.001)
    }

    @Test("a confirmation the list already holds is not written when it arrives late")
    func lateConfirmationKnownToList() throws {
        let (ledger, url) = makeLedger()
        defer { try? FileManager.default.removeItem(at: url) }
        let listAsOf = Date.now.addingTimeInterval(-100)
        ledger.prune(recordedBefore: .distantPast, listAsOf: listAsOf)

        let late = try Self.dose("taken", asOf: listAsOf.addingTimeInterval(-30), receivedAt: .now)
        let outcome = ledger.record(late)
        #expect(outcome == .knownToList)
        #expect(!outcome.leavesSlotOpen(late))
        #expect(ledger.read().isEmpty, "a later undo the list already shows is not painted over for the widget")

        let newer = try Self.dose("taken", asOf: listAsOf.addingTimeInterval(30), receivedAt: .now)
        #expect(ledger.record(newer) == .recorded)
        // Without asOf the ledger cannot order it and writes it as before.
        let (older, olderURL) = makeLedger()
        defer { try? FileManager.default.removeItem(at: olderURL) }
        older.prune(recordedBefore: .distantPast, listAsOf: listAsOf)
        #expect(try older.record(Self.dose("taken", asOf: nil, receivedAt: .now)) == .recorded)
    }

    @Test("a take stamped a moment before the list instant still speaks; a reopening gets no margin")
    func serverOrderMargin() {
        let listAsOf = Date.now
        let justBefore = listAsOf.addingTimeInterval(-ResolvedDose.serverOrderMargin / 2)
        let taken = ResolvedDose(medicationId: "med-1", slotAt: Self.slot, outcome: .taken, asOf: justBefore)
        let reopened = ResolvedDose(medicationId: "med-1", slotAt: Self.slot, outcome: .reopened, asOf: justBefore)
        #expect(taken.isNewer(than: nil, listAsOf: listAsOf))
        #expect(!reopened.isNewer(than: nil, listAsOf: listAsOf))
        #expect(reopened.isNewer(than: nil, listAsOf: listAsOf.addingTimeInterval(-1)))
    }

    // MARK: - Update path

    @Test("update path: the ledger file of the previous build (bare array, whole seconds) reads and is carried over")
    func previousBuildFile() throws {
        let (ledger, url) = makeLedger()
        defer { try? FileManager.default.removeItem(at: url) }
        let file = url.appendingPathComponent(ResolvedDoseLedger.filename)
        let recorded = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 - 3600).rounded(.down))
        let old = """
        [{"medicationId":"med-9","slotAt":"\(ISO8601DateFormatter().string(from: Self.slot))",\
        "takenAt":"\(ISO8601DateFormatter().string(from: recorded))","source":"WEB",\
        "recordedAt":"\(ISO8601DateFormatter().string(from: recorded))","intakeId":"row-9","outcome":"taken",\
        "origin":"own","writeKey":"key-9","awaitsUpload":true}]
        """
        try Data(old.utf8).write(to: file)

        let before = ledger.read()
        #expect(before.count == 1)
        #expect(before.first?.asOf == nil)
        #expect(before.first?.recordedAt == recorded)
        #expect(before.first?.isAwaitingUpload == true)
        #expect(ledger.listAsOf == nil)
        #expect(ledger.reopenings().isEmpty)

        // The first write of this build rewrites the file; the old entry stays.
        let asOf = Date(timeIntervalSince1970: 1_795_000_300.250)
        ledger.record(ResolvedDose(medicationId: "med-1", slotAt: Self.slot, outcome: .taken, asOf: asOf))
        let after = ResolvedDoseLedger(url: file).read()
        #expect(after.map(\.medicationId) == ["med-9", "med-1"])
        #expect(after.first?.writeKey == "key-9")
        #expect(after.first?.recordedAt == recorded)
        #expect(try abs(#require(after.last?.asOf).timeIntervalSince(asOf)) < 0.001, "asOf keeps its milliseconds on disk")
        // The entries stay the bare array with whole-second dates that the
        // previous build's reader decodes; the list instant lives beside it.
        struct PreviousEntry: Decodable {
            let medicationId: String
            let recordedAt: Date
            let outcome: MedicationIntakeOutcome?
        }
        let previous = JSONDecoder()
        previous.dateDecodingStrategy = .iso8601
        #expect(try previous.decode([PreviousEntry].self, from: Data(contentsOf: file)).count == 2)
        ledger.prune(recordedBefore: .distantPast, listAsOf: asOf)
        #expect(try previous.decode([PreviousEntry].self, from: Data(contentsOf: file)).count == 2)
        #expect(FileManager.default.fileExists(atPath: url.appendingPathComponent(ResolvedDoseLedger.listInstantFilename).path))
        #expect(AppContainer.accountDoseFilenames.contains(ResolvedDoseLedger.listInstantFilename), "logout removes it with the ledger")
        // The outbox still settles the old build's own write.
        #expect(ledger.settleOwnWrite(writeKey: "key-9", landed: true))
        #expect(ledger.read().first { $0.writeKey == "key-9" }?.isAwaitingUpload == false)
    }

    // MARK: - The fold

    @Test("a confirmation delivered late does not turn a row open that a newer list holds open")
    func lateConfirmationDoesNotOutvoteTheList() {
        let listAsOf = Date.now.addingTimeInterval(-60)
        let localAsOf = Date.now.addingTimeInterval(-55)
        // Taken at -300 s and undone before the list was read; APNs hands the
        // confirmation over only now.
        let late = ResolvedDose(
            medicationId: "med-1", slotAt: Self.slot, takenAt: Self.slot, recordedAt: .now, outcome: .taken,
            asOf: Date.now.addingTimeInterval(-300)
        )
        let rows = [Self.pending()]
        #expect(
            MedicationsStore.foldingResolvedDoses([late], into: rows, asOf: localAsOf, listAsOf: listAsOf).first?.status == .pending,
            "ordered on the server's clock the list is newer"
        )
        #expect(
            MedicationsStore.foldingResolvedDoses([late], into: rows, asOf: localAsOf).first?.status == .taken,
            "without HealthLog-As-Of the local times decide as before"
        )
        let newer = ResolvedDose(
            medicationId: "med-1", slotAt: Self.slot, takenAt: Self.slot, recordedAt: localAsOf.addingTimeInterval(-20),
            outcome: .taken, asOf: listAsOf.addingTimeInterval(10)
        )
        #expect(
            MedicationsStore.foldingResolvedDoses([newer], into: rows, asOf: localAsOf, listAsOf: listAsOf).first?.status == .taken,
            "a push the server recorded after the read speaks, whenever the phone got it"
        )
    }

    @Test("a slot reported open again turns the taken row open at once; an older note does not")
    func reopeningFoldsIntoTheRows() {
        let listAsOf = Date.now.addingTimeInterval(-60)
        let now = Self.slot.addingTimeInterval(600)
        let note = ResolvedDose(
            medicationId: "med-1", slotAt: Self.slot, intakeId: "intake-1", outcome: .reopened,
            asOf: listAsOf.addingTimeInterval(20)
        )
        let rows = [Self.taken()]
        let folded = MedicationsStore.foldingResolvedDoses(
            [], into: rows, asOf: .now, listAsOf: listAsOf, reopenings: [note], now: now
        ).first
        #expect(folded?.status == .pending)
        #expect(folded?.takenAt == nil)
        #expect(folded?.takenVia == nil)
        #expect(folded?.syncVersion == nil, "the take the version named is gone")
        #expect(folded?.doseState?.state == "due")
        #expect(folded?.doseState?.slotInstant == Self.slot)

        let before = MedicationsStore.foldingResolvedDoses(
            [], into: rows, asOf: .now, listAsOf: listAsOf, reopenings: [note], now: Self.slot.addingTimeInterval(-600)
        ).first
        #expect(before?.doseState?.state == "upcoming", "a dose taken ahead and undone is upcoming again")

        let stale = ResolvedDose(
            medicationId: "med-1", slotAt: Self.slot, outcome: .reopened, asOf: listAsOf.addingTimeInterval(-20)
        )
        #expect(
            MedicationsStore.foldingResolvedDoses([], into: rows, asOf: .now, listAsOf: listAsOf, reopenings: [stale]).first?
                .status == .taken,
            "rows read after the reopening that say taken are a later take"
        )
        let own = ResolvedDose(
            medicationId: "med-1", slotAt: Self.slot, outcome: .taken, origin: ResolvedDose.ownWriteOrigin,
            writeKey: "key-1", awaitsUpload: true
        )
        #expect(
            MedicationsStore.foldingResolvedDoses([own], into: rows, asOf: .now, listAsOf: listAsOf, reopenings: [note]).first?
                .status == .taken,
            "an own take the server has not seen is not reopened"
        )
    }

    // MARK: - The today read

    /// Answers the today read like 1.49.0: `ETag`, `HealthLog-As-Of`, and
    /// `304` for a matching `If-None-Match`.
    private final class ConditionalServer: APIClientProtocol, APIConditionalReading, @unchecked Sendable {
        var intakes: [MedicationIntake]
        var asOf: Date
        var sendsAsOf = true
        private(set) var conditionsSeen: [String?] = []
        private(set) var notModifiedAnswers = 0

        init(intakes: [MedicationIntake], asOf: Date) {
            self.intakes = intakes
            self.asOf = asOf
        }

        private var etag: String {
            "\"v-\(intakes.map { "\($0.id):\($0.status.rawValue)" }.joined(separator: ","))\""
        }

        func conditionalRead<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> ConditionalAnswer<T> {
            guard request.query.contains(where: { $0.1 == "today" }) else { throw HLError.unknown("not stubbed") }
            let condition = request.extraHeaders["If-None-Match"]
            conditionsSeen.append(condition)
            var headers = ["ETag": etag, "Cache-Control": "private, no-cache"]
            if sendsAsOf { headers["HealthLog-As-Of"] = DoseFreshness149Tests.iso(asOf) }
            let url = try #require(URL(string: "https://example.invalid/api/medications/intake"))
            let matched = condition == etag
            let response = try #require(HTTPURLResponse(
                url: url, statusCode: matched ? 304 : 200, httpVersion: "HTTP/2", headerFields: headers
            ))
            if matched {
                notModifiedAnswers += 1
                return .notModified(response)
            }
            guard let value = intakes as? T else { throw HLError.unknown("not stubbed") }
            return .fresh(value, response)
        }

        func send<T: Decodable & Sendable>(_: APIRequest<T>) async throws -> T {
            if let empty = [ComplianceDay]() as? T { return empty }
            if let empty = [MedicationWireDTO]() as? T { return empty }
            throw HLError.unknown("not stubbed")
        }

        func sendVoid(_: APIRequest<EmptyPayload>) async throws {
            throw HLError.unknown("not stubbed")
        }

        func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
            throw HLError.unknown("not stubbed")
        }
    }

    @Test("the today read sends If-None-Match; a 304 returns the held rows with the newer HealthLog-As-Of")
    func conditionalTodayRead() async throws {
        let first = Date(timeIntervalSince1970: 1_795_000_100.125)
        let server = ConditionalServer(intakes: [Self.pending()], asOf: first)
        let repo = try MedicationsRepository(api: server, outbox: OutboxQueue(inMemory: true))

        let rows = try await repo.todayIntakes()
        #expect(rows == [Self.pending()])
        #expect(server.conditionsSeen == [nil], "nothing held yet, so no condition")
        #expect(try abs(#require(await repo.todayListAsOf(matching: rows)).timeIntervalSince(first)) < 0.001)

        let second = first.addingTimeInterval(40)
        server.asOf = second
        let again = try await repo.todayIntakes()
        #expect(again == rows)
        #expect(server.notModifiedAnswers == 1)
        #expect(server.conditionsSeen.last.flatMap(\.self)?.hasPrefix("\"v-") == true)
        #expect(
            try abs(#require(await repo.todayListAsOf(matching: again)).timeIntervalSince(second)) < 0.001,
            "on a 304 the instant is when the rows were confirmed current"
        )

        // The list changed: 200, new rows, new tag.
        server.intakes = [Self.taken()]
        server.asOf = second.addingTimeInterval(40)
        let changed = try await repo.todayIntakes()
        #expect(changed == [Self.taken()])
        #expect(server.notModifiedAnswers == 1)
        #expect(await repo.todayListAsOf(matching: rows) == nil, "an instant never describes another list")

        await repo.forgetTodayRead()
        _ = try await repo.todayIntakes()
        #expect(server.conditionsSeen.last == .some(nil), "after logout the next account reads unconditionally")
    }

    @Test("a server without the header leaves the list unstamped and the local order in place")
    func olderServerHasNoListInstant() async throws {
        let server = ConditionalServer(intakes: [Self.pending()], asOf: .now)
        server.sendsAsOf = false
        let repo = try MedicationsRepository(api: server, outbox: OutboxQueue(inMemory: true))
        let rows = try await repo.todayIntakes()
        #expect(await repo.todayListAsOf(matching: rows) == nil)
    }

    // MARK: - The store

    private struct World {
        let store: MedicationsStore
        let ledger: ResolvedDoseLedger
        let ledgerURL: URL
    }

    private func makeWorld(_ server: ConditionalServer) throws -> World {
        let store = try MedicationsStore(repo: MedicationsRepository(api: server, outbox: OutboxQueue(inMemory: true)))
        store.externalTakeLog = ExternalTakeLog(url: nil)
        store.derivedIntakeSynthesisEnabledProvider = { false }
        let (ledger, url) = makeLedger()
        store.resolvedDoseLedger = ledger
        return World(store: store, ledger: ledger, ledgerURL: url)
    }

    @Test("after a load the store orders the ledger against HealthLog-As-Of: a late confirmation changes nothing")
    func storeHoldsLateConfirmationAgainstTheList() async throws {
        let listAsOf = Date.now.addingTimeInterval(-5)
        let world = try makeWorld(ConditionalServer(intakes: [Self.pending()], asOf: listAsOf))
        defer { try? FileManager.default.removeItem(at: world.ledgerURL) }
        // Before the load: recorded by the server ahead of the list, received
        // by this phone just now (so the local cutoff would keep it).
        world.ledger.record(ResolvedDose(
            medicationId: "med-1", slotAt: Self.slot, takenAt: Self.slot, recordedAt: .now.addingTimeInterval(60),
            outcome: .taken, asOf: listAsOf.addingTimeInterval(-120)
        ))

        await world.store.load(force: true)
        #expect(world.store.todayIntakes.first?.status == .pending, "the list is newer on the server's clock")
        #expect(world.ledger.read().isEmpty, "and the entry is cut against the server's instant")
        #expect(try abs(#require(world.store.contract.todayListAsOf).timeIntervalSince(listAsOf)) < 0.001)

        // After the load: the same kind of push arrives late.
        let late = try Self.dose("taken", asOf: listAsOf.addingTimeInterval(-60), receivedAt: .now)
        #expect(world.ledger.record(late) == .knownToList)
        world.store.refreshDoseStateIfStale()
        #expect(world.store.todayIntakes.first?.status == .pending)

        // A push the server recorded after the read does speak.
        try world.ledger.record(Self.dose("taken", asOf: listAsOf.addingTimeInterval(3), receivedAt: .now))
        world.store.refreshDoseStateIfStale()
        #expect(world.store.todayIntakes.first?.status == .taken)
    }

    @Test("a reopening reaches the store: the taken row is open, the effects run, the reload starts")
    func storeReopensTheSlot() async throws {
        let listAsOf = Date.now.addingTimeInterval(-5)
        let server = ConditionalServer(intakes: [Self.taken()], asOf: listAsOf)
        let world = try makeWorld(server)
        defer { try? FileManager.default.removeItem(at: world.ledgerURL) }
        await world.store.load(force: true)
        #expect(world.store.todayIntakes.first?.status == .taken)
        var effects = 0
        world.store.onIntakesDidChange = { effects += 1 }

        // Undone on the web; the extension wrote the note.
        try world.ledger.record(Self.dose("reopened", asOf: listAsOf.addingTimeInterval(3), receivedAt: .now))
        server.intakes = [Self.pending()]
        server.asOf = Date.now
        world.store.refreshDoseStateIfStale()

        #expect(world.store.todayIntakes.first?.status == .pending, "open at once, before the server answers")
        #expect(effects >= 1, "reminders, widget snapshot and Live Activity are planned for the open slot")
        #expect(
            !world.store.plannerResolvedSlots.contains { $0.medicationId == "med-1" },
            "the planners no longer treat the slot as resolved, so its reminder is planned again"
        )
        if let reload = world.store.foregroundRevalidationTask { await reload.value }
        #expect(world.store.todayIntakes.first?.status == .pending)
    }

    @Test("logout forgets the list instant")
    func logoutForgetsTheInstant() async throws {
        let world = try makeWorld(ConditionalServer(intakes: [Self.pending()], asOf: .now))
        defer { try? FileManager.default.removeItem(at: world.ledgerURL) }
        await world.store.load(force: true)
        #expect(world.store.contract.todayListAsOf != nil)
        world.store.clearOnLogout()
        #expect(world.store.contract.todayListAsOf == nil)
    }
}
