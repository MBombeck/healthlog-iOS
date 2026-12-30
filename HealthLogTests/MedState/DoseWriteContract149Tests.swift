// swiftlint:disable file_length force_unwrapping type_body_length
#if !SWIFT_PACKAGE
    import Foundation
    @testable import HealthLog
    import Synchronization
    import Testing

    // Server 1.49.0, contract part 2 §3.1 to §3.4 and §3.6: the slot an intake
    // answer names (`slotInstant`) is the slot the app resolves, an occupied pin
    // says when the dose was taken, the take rule of the single route, and the
    // window read through `resolved-slots`. An installation that still talks to
    // a server before 1.49.0 (no `slotInstant`, no key) behaves as it did.

    /// Answers each request through a closure and records it.
    private final class ScriptedAPI: APIClientProtocol, @unchecked Sendable {
        struct Call: Sendable {
            let method: String
            let path: String
            let bodyData: Data?

            var body: [String: Any] {
                bodyData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            }

            /// The first entry of a bulk body.
            var entry: [String: Any] {
                (body["entries"] as? [[String: Any]])?.first ?? [:]
            }
        }

        private let recorded = Mutex<[Call]>([])
        private let handler = Mutex<@Sendable (Call) throws -> String>({ _ in throw HLError.offline })

        init(_ answer: @escaping @Sendable (Call) throws -> String) {
            handler.withLock { $0 = answer }
        }

        func answer(_ next: @escaping @Sendable (Call) throws -> String) {
            handler.withLock { $0 = next }
        }

        var calls: [Call] {
            recorded.withLock { $0 }
        }

        func calls(to suffix: String) -> [Call] {
            calls.filter { $0.path.hasSuffix(suffix) }
        }

        func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
            let call = Call(method: request.method.rawValue, path: request.path, bodyData: request.body)
            recorded.withLock { $0.append(call) }
            let json = try handler.withLock { $0 }(call)
            return try JSONDecoder.hlDefault.decode(T.self, from: Data(json.utf8))
        }

        func sendVoid(_ request: APIRequest<EmptyPayload>) async throws {
            _ = try await send(request)
        }

        func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
            throw HLError.unknown("not stubbed")
        }
    }

    private final class Flag: @unchecked Sendable {
        private let value = Mutex(false)

        var isOn: Bool {
            get { value.withLock { $0 } }
            set { value.withLock { $0 = newValue } }
        }
    }

    private enum Clock {
        /// 22.11.2026 12:00:00 UTC, on the second (the encoder writes seconds).
        static let noon = ISO8601DateFormatter().date(from: "2026-11-22T12:00:00Z")!

        static func plus(hours: Double) -> Date {
            noon.addingTimeInterval(hours * 3600)
        }

        static func iso(_ date: Date) -> String {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter.string(from: date)
        }

        static func date(_ raw: Any?) -> Date? {
            (raw as? String).flatMap(IntakeAnsweredSlot.parse)
        }
    }

    private struct World {
        let api: ScriptedAPI
        let repo: MedicationsRepository
        let ledger: ResolvedDoseLedger
        let ledgerURL: URL

        init(_ answer: @escaping @Sendable (ScriptedAPI.Call) throws -> String) throws {
            api = ScriptedAPI(answer)
            ledgerURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("dose-write-149-\(UUID().uuidString).json")
            ledger = ResolvedDoseLedger(url: ledgerURL)
            repo = try MedicationsRepository(api: api, outbox: OutboxQueue(inMemory: true), ownDoseLedger: ledger)
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: ledgerURL)
            try? FileManager.default.removeItem(atPath: ledgerURL.path + ".lock")
        }
    }

    private enum Answers {
        /// A bulk answer with one entry; `slotInstant` is spliced in raw
        /// (`nil` leaves the field off, as a server before 1.49.0 does).
        static func bulk(status: String = "inserted", slotInstant: String?, extra: String = "") -> String {
            let slot = slotInstant.map { ",\"slotInstant\":\($0)" } ?? ""
            return """
            {"processed":1,"inserted":1,"updated":0,"duplicates":0,"skipped":[],
             "entries":[{"index":0,"status":"\(status)","id":"row-1","syncVersion":3\(slot)\(extra)}]}
            """
        }

        static func quoted(_ date: Date) -> String {
            "\"\(Clock.iso(date))\""
        }

        /// A single-route answer.
        static func single(scheduledFor: Date, takenAt: Date?, skipped: Bool = false, slotInstant: String?) -> String {
            let slot = slotInstant.map { ",\"slotInstant\":\($0)" } ?? ""
            let taken = takenAt.map { quoted($0) } ?? "null"
            return """
            {"id":"intake-1","medicationId":"m1","scheduledFor":\(quoted(scheduledFor)),"takenAt":\(taken),
             "skipped":\(skipped),"alreadyTaken":false,"takenVia":"APP","syncVersion":1\(slot)}
            """
        }
    }

    // MARK: - §3.2 the bulk answer's slot

    @Suite("1.49.0 §3.2 — the bulk answer's slotInstant is the slot the app resolves", .serialized)
    struct DoseWriteBulkSlot149Tests {
        @Test("the ledger entry sits on the slot the answer names, not on the one the write named")
        func ledgerFollowsAnswer() async throws {
            let sent = Clock.plus(hours: -1)
            let canonical = sent.addingTimeInterval(-60)
            let world = try World { _ in Answers.bulk(slotInstant: Answers.quoted(canonical)) }
            defer { world.cleanUp() }

            let receipt = try await world.repo.recordFromReminderReturningReceipt(
                medicationId: "m1", scheduledFor: sent, status: .taken, takenAt: sent
            )

            #expect(receipt?.slot == .slot(canonical))
            #expect(receipt?.rowID == "row-1")
            let entries = world.ledger.read()
            #expect(entries.count == 1)
            #expect(entries.first?.slotAt == canonical)
            #expect(entries.first?.origin == ResolvedDose.ownWriteOrigin)
        }

        @Test("slotInstant null is an extra dose: no slot is resolved, whatever the write named")
        func extraDoseResolvesNothing() async throws {
            let sent = Clock.plus(hours: 7)
            let world = try World { _ in Answers.bulk(slotInstant: "null") }
            defer { world.cleanUp() }

            let receipt = try await world.repo.recordFromReminderReturningReceipt(
                medicationId: "m1", scheduledFor: sent, status: .taken, takenAt: Clock.noon,
                aheadSlotPolicy: .scheduledForAsSent
            )

            #expect(receipt?.slot == IntakeAnsweredSlot.noSlot)
            #expect(receipt?.slot.isExtraDose == true)
            #expect(world.ledger.read().isEmpty, "the evening dose is still open")
        }

        @Test("update path: an answer without slotInstant (a server before 1.49.0) keeps the slot the write named")
        func olderServerKeepsSentSlot() async throws {
            let sent = Clock.plus(hours: -1)
            let world = try World { EmptyDoseHistory.isAsked($0.path) ? EmptyDoseHistory.json : Answers.bulk(slotInstant: nil) }
            defer { world.cleanUp() }

            let receipt = try await world.repo.recordFromReminderReturningReceipt(
                medicationId: "m1", scheduledFor: sent, status: .skipped
            )

            #expect(receipt?.slot == .unstated)
            #expect(world.ledger.read().map(\.slotAt) == [sent])
            #expect(world.ledger.read().first?.outcome == .skipped)
        }

        @Test("an unreadable slotInstant says nothing and never costs the entry")
        func unreadableSlot() async throws {
            let sent = Clock.plus(hours: -1)
            let world = try World { _ in Answers.bulk(slotInstant: "17") }
            defer { world.cleanUp() }

            let receipt = try await world.repo.recordFromReminderReturningReceipt(
                medicationId: "m1", scheduledFor: sent, status: .taken, takenAt: sent
            )

            #expect(receipt?.slot == .unstated)
            #expect(receipt?.rowID == "row-1")
            #expect(world.ledger.read().map(\.slotAt) == [sent])
        }

        @Test("update path: a take an older build queued on a far slot lands as an extra dose and opens the slot again")
        func queuedTakeLandsAsExtraDose() async throws {
            let sent = Clock.plus(hours: 7)
            let world = try World { _ in throw HLError.offline }
            defer { world.cleanUp() }
            let key = IdempotencyKey()

            await #expect(throws: HLError.self) {
                _ = try await world.repo.recordFromReminderReturningReceipt(
                    medicationId: "m1", scheduledFor: sent, status: .taken, takenAt: Clock.noon, idempotencyKey: key,
                    aheadSlotPolicy: .scheduledForAsSent
                )
            }
            #expect(world.ledger.read().map(\.slotAt) == [sent])
            #expect(world.ledger.read().first?.isAwaitingUpload == true)

            world.api.answer { _ in Answers.bulk(slotInstant: "null") }
            let entry = MedicationsRepository.BulkIntakeEntry(
                medicationId: "m1", scheduledFor: sent, takenAt: Clock.noon, skipped: false, idempotencyKey: key.raw
            )
            try await world.repo.replayReminderIntake(entry: entry, idempotencyKey: key.raw)
            await world.repo.settleOwnDose(writeKey: key.raw, landed: true)

            #expect(world.ledger.read().isEmpty)
        }

        @Test("a queued take that lands on another slot moves its ledger entry there")
        func queuedTakeLandsOnAnotherSlot() async throws {
            let sent = Clock.plus(hours: -1)
            let canonical = Clock.plus(hours: -2)
            let world = try World { _ in throw HLError.offline }
            defer { world.cleanUp() }
            let key = IdempotencyKey()

            await #expect(throws: HLError.self) {
                _ = try await world.repo.recordFromReminderReturningReceipt(
                    medicationId: "m1", scheduledFor: sent, status: .taken, takenAt: sent, idempotencyKey: key
                )
            }
            world.api.answer { _ in Answers.bulk(slotInstant: Answers.quoted(canonical)) }
            let entry = MedicationsRepository.BulkIntakeEntry(
                medicationId: "m1", scheduledFor: sent, takenAt: sent, skipped: false, idempotencyKey: key.raw
            )
            try await world.repo.replayReminderIntake(entry: entry, idempotencyKey: key.raw)
            await world.repo.settleOwnDose(writeKey: key.raw, landed: true)

            let entries = world.ledger.read()
            #expect(entries.map(\.slotAt) == [canonical])
            #expect(entries.first?.isAwaitingUpload == false)
            #expect(entries.first?.writeKey == key.raw)
        }

        @Test("a queued take that lands on the slot it named keeps its entry")
        func queuedTakeLandsOnItsSlot() async throws {
            let sent = Clock.plus(hours: -1)
            let world = try World { _ in throw HLError.offline }
            defer { world.cleanUp() }
            let key = IdempotencyKey()

            await #expect(throws: HLError.self) {
                _ = try await world.repo.recordFromReminderReturningReceipt(
                    medicationId: "m1", scheduledFor: sent, status: .taken, takenAt: sent, idempotencyKey: key
                )
            }
            world.api.answer { _ in Answers.bulk(slotInstant: Answers.quoted(sent)) }
            let entry = MedicationsRepository.BulkIntakeEntry(
                medicationId: "m1", scheduledFor: sent, takenAt: sent, skipped: false, idempotencyKey: key.raw
            )
            try await world.repo.replayReminderIntake(entry: entry, idempotencyKey: key.raw)

            #expect(world.ledger.read().map(\.slotAt) == [sent])
        }
    }

    // MARK: - §3.3 the occupied pin

    @Suite("1.49.0 §3.3 — an occupied pin names the take that holds the slot", .serialized)
    struct DoseWriteOccupiedPin149Tests {
        /// The `MedicationAlreadyTaken` a write throws, or `nil`.
        private static func alreadyTaken(_ write: () async throws -> Void) async -> MedicationAlreadyTaken? {
            do {
                try await write()
                return nil
            } catch let already as MedicationAlreadyTaken {
                return already
            } catch {
                Issue.record("unexpected error: \(error)")
                return nil
            }
        }

        @Test("bulk force_slot_occupied carries takenAt and takenVia into the already-taken notice")
        func bulkOccupiedNamesTheTake() async throws {
            let slot = Clock.plus(hours: 1)
            let heldAt = Clock.plus(hours: -0.5)
            let world = try World { _ in
                """
                {"processed":1,"inserted":0,"updated":0,"duplicates":0,"skipped":[{"index":0,"reason":"force_slot_occupied"}],
                 "entries":[{"index":0,"status":"skipped","reason":"force_slot_occupied",
                 "slotInstant":\(Answers.quoted(slot)),"takenAt":\(Answers.quoted(heldAt)),"takenVia":"WEB"}]}
                """
            }
            defer { world.cleanUp() }

            let thrown = await Self.alreadyTaken {
                _ = try await world.repo.recordFromReminderReturningReceipt(
                    medicationId: "m1", scheduledFor: slot, status: .taken, takenAt: Clock.noon, forceSlotInstant: slot
                )
            }
            #expect(thrown != nil, "the write must read as already taken")
            #expect(thrown?.takenAt == heldAt)
            #expect(thrown?.source == "WEB")
            #expect(thrown?.message.contains(heldAt.formatted(date: .omitted, time: .shortened)) == true)
            #expect(world.ledger.read().isEmpty, "nothing was written")
        }

        @Test("a slot a skip holds has neither field and still reads as already taken, never as a failure")
        func bulkOccupiedBySkip() async throws {
            let slot = Clock.plus(hours: 1)
            let world = try World { _ in
                """
                {"processed":1,"inserted":0,"updated":0,"duplicates":0,"skipped":[],
                 "entries":[{"index":0,"status":"skipped","reason":"force_slot_occupied",
                 "slotInstant":\(Answers.quoted(slot)),"takenAt":null,"takenVia":null}]}
                """
            }
            defer { world.cleanUp() }

            let thrown = await Self.alreadyTaken {
                _ = try await world.repo.recordFromReminderReturningReceipt(
                    medicationId: "m1", scheduledFor: slot, status: .taken, takenAt: Clock.noon, forceSlotInstant: slot
                )
            }
            #expect(thrown != nil, "the write must read as already taken")
            #expect(thrown?.takenAt == nil)
            #expect(thrown?.source == nil)
        }

        @Test("the 422 of the single route names the take from meta")
        func single422ReadsMeta() throws {
            let heldAt = Clock.plus(hours: -0.5)
            let body = """
            {"data":null,"error":"forceSlotInstant already carries a recorded dose action",
             "meta":{"errorCode":"medications.intake.force_slot.occupied","requestId":"r1",
             "slotInstant":"\(Clock.iso(Clock.plus(hours: 1)))","takenAt":"\(Clock.iso(heldAt))","takenVia":"TELEGRAM"}}
            """
            let error = try #require(IntakeWriteRefusal.occupiedPin(
                status: 422, code: IntakeWriteRefusal.forceSlotOccupiedCode, body: Data(body.utf8)
            ))
            guard case let .server(status, code, message) = error else {
                Issue.record("not a server error")
                return
            }
            #expect(status == 422)
            #expect(code == IntakeWriteRefusal.forceSlotHeldByTakeCode)
            #expect(message == MedicationAlreadyTaken(takenAt: heldAt, source: "TELEGRAM").message)
            #expect(message.contains(heldAt.formatted(date: .omitted, time: .shortened)))
            #expect(IntakeWriteRefusal.explained(error) == error, "the sentence is kept as it is")
        }

        @Test("a 422 without a take in meta keeps the plain sentence: a skip on the slot, a lost race, another code")
        func single422WithoutTake() {
            let skip = """
            {"data":null,"error":"x","meta":{"errorCode":"medications.intake.force_slot.occupied",
             "slotInstant":"\(Clock.iso(Clock.noon))","takenAt":null,"takenVia":null}}
            """
            let codeOnly = #"{"data":null,"error":"x","meta":{"errorCode":"medications.intake.force_slot.occupied"}}"#
            let code = IntakeWriteRefusal.forceSlotOccupiedCode
            #expect(IntakeWriteRefusal.occupiedPin(status: 422, code: code, body: Data(skip.utf8)) == nil)
            #expect(IntakeWriteRefusal.occupiedPin(status: 422, code: code, body: Data(codeOnly.utf8)) == nil)
            #expect(IntakeWriteRefusal.occupiedPin(status: 409, code: code, body: Data(skip.utf8)) == nil)
            #expect(IntakeWriteRefusal.occupiedPin(
                status: 422, code: IntakeWriteRefusal.forceSlotInvalidCode, body: Data(skip.utf8)
            ) == nil)
            let plain = IntakeWriteRefusal.explained(.server(status: 422, code: code, message: "x"))
            guard case let .server(_, _, message) = plain else {
                Issue.record("not a server error")
                return
            }
            #expect(message != "x", "the raw server text is never shown")
        }
    }

    // MARK: - §3.1 the take rule

    @Suite("1.49.0 §3.1 — which slot field a take sends", .serialized)
    struct DoseWriteTakeRule149Tests {
        @Test("due, overdue or missed: scheduledFor; upcoming up to six hours ahead: the pin; further: an extra dose")
        func bindingBoundaries() {
            let now = Clock.noon
            #expect(DoseTakeRule.binding(slot: now.addingTimeInterval(-30 * 3600), takenAt: now) == .scheduledFor, "however late")
            #expect(DoseTakeRule.binding(slot: now, takenAt: now) == .scheduledFor)
            #expect(DoseTakeRule.binding(slot: now.addingTimeInterval(3600), takenAt: now) == .scheduledFor, "due from T-60")
            #expect(DoseTakeRule.binding(slot: now.addingTimeInterval(3601), takenAt: now) == .pinned)
            #expect(DoseTakeRule.binding(slot: now.addingTimeInterval(6 * 3600), takenAt: now) == .pinned)
            #expect(DoseTakeRule.binding(slot: now.addingTimeInterval(6 * 3600 + 1), takenAt: now) == .extraDose)
        }

        @Test("the single route's fields: a skip and a pin go out as named, extraDose never rides with a slot")
        func singleRouteFields() {
            let now = Clock.noon
            let ahead = Clock.plus(hours: 2)
            let skip = DoseTakeRule.singleRouteFields(
                scheduledFor: ahead, forceSlotInstant: nil, takenAt: now, skipped: true, extraDose: true
            )
            #expect(skip == .init(scheduledFor: ahead, forceSlotInstant: nil, extraDose: false))
            let pin = DoseTakeRule.singleRouteFields(
                scheduledFor: nil, forceSlotInstant: ahead, takenAt: now, skipped: false, extraDose: true
            )
            #expect(pin == .init(scheduledFor: nil, forceSlotInstant: ahead, extraDose: false))
            let extra = DoseTakeRule.singleRouteFields(
                scheduledFor: nil, forceSlotInstant: nil, takenAt: now, skipped: false, extraDose: true
            )
            #expect(extra == .init(scheduledFor: nil, forceSlotInstant: nil, extraDose: true))
            let plain = DoseTakeRule.singleRouteFields(
                scheduledFor: nil, forceSlotInstant: nil, takenAt: now, skipped: false, extraDose: false
            )
            #expect(plain == .init(scheduledFor: nil, forceSlotInstant: nil, extraDose: false))
        }

        private func singleBody(
            scheduledFor: Date?,
            takenAt: Date,
            skipped: Bool = false,
            extraDose: Bool = false
        ) async throws -> [String: Any] {
            let world = try World { call in
                EmptyDoseHistory.isAsked(call.path) ? EmptyDoseHistory.json : Answers.single(
                    scheduledFor: takenAt,
                    takenAt: skipped ? nil : takenAt,
                    skipped: skipped,
                    slotInstant: "null"
                )
            }
            defer { world.cleanUp() }
            _ = try await world.repo.logIntakeReturningSlot(
                medicationId: "m1", scheduledFor: scheduledFor, takenAt: takenAt, skipped: skipped, extraDose: extraDose
            )
            return try #require(world.api.calls(to: "/api/medications/m1/intake").first).body
        }

        @Test("single route: a slot behind the take goes out as scheduledFor")
        func slotBehind() async throws {
            let slot = Clock.plus(hours: -1)
            let body = try await singleBody(scheduledFor: slot, takenAt: Clock.noon)
            #expect(Clock.date(body["scheduledFor"]) == slot)
            #expect(body["forceSlotInstant"] == nil)
            #expect(body["extraDose"] == nil)
        }

        @Test("single route: a due dose 30 minutes ahead keeps scheduledFor")
        func dueDoseAheadKeepsScheduledFor() async throws {
            let slot = Clock.plus(hours: 0.5)
            let body = try await singleBody(scheduledFor: slot, takenAt: Clock.noon)
            #expect(Clock.date(body["scheduledFor"]) == slot)
            #expect(body["forceSlotInstant"] == nil)
            #expect(body["extraDose"] == nil)
        }

        @Test("single route: an upcoming dose two hours ahead is pinned, never sent as scheduledFor")
        func slotAheadIsPinned() async throws {
            let slot = Clock.plus(hours: 2)
            let body = try await singleBody(scheduledFor: slot, takenAt: Clock.noon)
            #expect(body["scheduledFor"] == nil)
            #expect(Clock.date(body["forceSlotInstant"]) == slot)
            #expect(body["extraDose"] == nil)
        }

        @Test("single route: a slot more than six hours ahead is an extra dose with no slot field")
        func slotFarAheadIsExtraDose() async throws {
            let body = try await singleBody(scheduledFor: Clock.plus(hours: 7), takenAt: Clock.noon)
            #expect(body["scheduledFor"] == nil)
            #expect(body["forceSlotInstant"] == nil)
            #expect(body["extraDose"] as? Bool == true)
        }

        @Test("single route: the form's extra dose says so; a plain take without a slot does not")
        func extraDoseFlag() async throws {
            let extra = try await singleBody(scheduledFor: nil, takenAt: Clock.noon, extraDose: true)
            #expect(extra["extraDose"] as? Bool == true)
            #expect(extra["scheduledFor"] == nil)
            let plain = try await singleBody(scheduledFor: nil, takenAt: Clock.noon)
            #expect(plain["extraDose"] == nil, "as-needed and back-logged takes are unchanged")
        }

        @Test("single route: a skip keeps the slot it names, ahead or not")
        func skipAhead() async throws {
            let slot = Clock.plus(hours: 2)
            let body = try await singleBody(scheduledFor: slot, takenAt: Clock.noon, skipped: true)
            #expect(Clock.date(body["scheduledFor"]) == slot)
            #expect(body["forceSlotInstant"] == nil)
            #expect(body["extraDose"] == nil)
            #expect(body["skipped"] as? Bool == true)
        }

        @Test("update path: an outbox body written before extraDose replays byte-compatible")
        func olderOutboxBody() throws {
            let stored = #"{"scheduledFor":"2026-11-22T11:00:00Z","takenAt":"2026-11-22T12:00:00Z","skipped":false,"idempotencyKey":"k1"}"#
            let body = try JSONDecoder.hlDefault.decode(MedicationsRepository.MedicationIdIntakeBody.self, from: Data(stored.utf8))
            #expect(body.extraDose == nil)
            let object = try #require(
                try JSONSerialization.jsonObject(with: JSONEncoder.hlDefault.encode(body)) as? [String: Any]
            )
            #expect(object["extraDose"] == nil)
            #expect(object["scheduledFor"] as? String == "2026-11-22T11:00:00Z")
        }

        @Test("the form: an extra take carries extraDose, a counted take and a skip do not")
        func formWrite() {
            let slot = IntakeSlotAttribution.Slot(time: TimeOfDay(hour: 19, minute: 0), instant: Clock.plus(hours: 7), gapMinutes: 120)
            let extra = IntakeFormWrite(
                attribution: .extra(nearSlot: slot), takenAt: Clock.noon, skipped: false, dose: "", configuredDose: "5 mg"
            )
            #expect(extra.extraDose)
            #expect(extra.scheduledFor == nil)
            #expect(extra.forceSlotInstant == nil)
            let counted = IntakeFormWrite(
                attribution: .slot(slot), takenAt: Clock.noon, skipped: false, dose: "", configuredDose: "5 mg"
            )
            #expect(!counted.extraDose)
            let late = IntakeFormWrite(
                attribution: .late(slot), takenAt: Clock.noon, skipped: false, dose: "", configuredDose: "5 mg"
            )
            #expect(!late.extraDose)
            let skip = IntakeFormWrite(
                attribution: .skip(slot), takenAt: Clock.noon, skipped: true, dose: "", configuredDose: "5 mg"
            )
            #expect(!skip.extraDose)
        }

        @MainActor
        @Test("the form says which dose an extra dose leaves open, before the save")
        func formLine() {
            let slot = IntakeSlotAttribution.Slot(time: TimeOfDay(hour: 19, minute: 0), instant: Clock.plus(hours: 7), gapMinutes: 120)
            let named = MedicationIntakeForm.line(for: .extra(nearSlot: slot))
            #expect(named.contains(MedicationIntakeForm.clock(slot)))
            let plain = MedicationIntakeForm.line(for: .extra(nearSlot: nil))
            #expect(plain != named)
        }

        // MARK: One-tap takes (bulk route)

        private struct OneTap {
            let calls: [ScriptedAPI.Call]
            let receipt: ReminderIntakeReceipt?
            let ledger: [ResolvedDose]
        }

        /// The requests a one-tap take sends under `policy`.
        private func oneTap(
            policy: BulkAheadSlotPolicy?,
            slot: Date,
            status: IntakeStatus = .taken,
            callerPin: Date? = nil
        ) async throws -> OneTap {
            let world = try World { call in
                if EmptyDoseHistory.isAsked(call.path) { return EmptyDoseHistory.json }
                return call.path.hasSuffix("/intake/bulk")
                    ? Answers.bulk(slotInstant: Answers.quoted(slot))
                    : Answers.single(scheduledFor: Clock.noon, takenAt: Clock.noon, slotInstant: "null")
            }
            defer { world.cleanUp() }
            let receipt = if let policy {
                try await world.repo.recordFromReminderReturningReceipt(
                    medicationId: "m1", scheduledFor: slot, status: status, takenAt: Clock.noon,
                    forceSlotInstant: callerPin, aheadSlotPolicy: policy
                )
            } else {
                try await world.repo.recordFromReminderReturningReceipt(
                    medicationId: "m1", scheduledFor: slot, status: status, takenAt: Clock.noon,
                    forceSlotInstant: callerPin
                )
            }
            return OneTap(calls: world.api.calls, receipt: receipt, ledger: world.ledger.read())
        }

        @Test("the rule is the default")
        func ruleIsDefault() {
            #expect(BulkAheadSlotPolicy.current == .takeRule)
        }

        @Test("one tap, by default: an overdue or due dose goes to the bulk route with scheduledFor alone")
        func oneTapDue() async throws {
            for slot in [Clock.plus(hours: -30), Clock.plus(hours: -1), Clock.noon, Clock.plus(hours: 0.75)] {
                let sent = try await oneTap(policy: nil, slot: slot)
                #expect(sent.calls.map(\.path) == ["/api/medications/intake/bulk"])
                let entry = try #require(sent.calls.first).entry
                #expect(Clock.date(entry["scheduledFor"]) == slot)
                #expect(entry["forceSlotInstant"] == nil)
                #expect(entry["extraDose"] == nil)
                #expect(sent.ledger.map(\.slotAt) == [slot])
            }
        }

        @Test("one tap, by default: an upcoming dose up to six hours ahead is pinned on the bulk route")
        func oneTapUpcoming() async throws {
            for slot in [Clock.plus(hours: 2), Clock.plus(hours: 6)] {
                let sent = try await oneTap(policy: nil, slot: slot)
                #expect(sent.calls.map(\.path) == ["/api/medications/intake/bulk"])
                let entry = try #require(sent.calls.first).entry
                #expect(Clock.date(entry["forceSlotInstant"]) == slot)
                #expect(Clock.date(entry["scheduledFor"]) == slot)
                #expect(sent.receipt?.slot == .slot(slot))
                #expect(sent.ledger.map(\.slotAt) == [slot])
            }
        }

        @Test("one tap, by default: a dose more than six hours ahead goes to the single route as an extra dose")
        func oneTapFarAhead() async throws {
            let sent = try await oneTap(policy: nil, slot: Clock.plus(hours: 7))
            #expect(sent.calls.map(\.path) == ["/api/medications/m1/intake"], "the bulk entry has no extraDose")
            let body = try #require(sent.calls.first).body
            #expect(body["extraDose"] as? Bool == true)
            #expect(body["scheduledFor"] == nil)
            #expect(body["forceSlotInstant"] == nil)
            #expect(Clock.date(body["takenAt"]) == Clock.noon)
            #expect(sent.receipt?.slot == IntakeAnsweredSlot.noSlot)
            #expect(sent.receipt?.rowID == "intake-1")
            #expect(sent.ledger.isEmpty, "the evening dose stays open")
        }

        @Test("one tap far ahead keeps the caller's key and operation id, so an undo finds the row or the queued entry")
        func oneTapFarAheadKeepsKey() async throws {
            let world = try World { _ in throw HLError.offline }
            defer { world.cleanUp() }
            let key = IdempotencyKey()
            let operationID = UUID()

            await #expect(throws: HLError.self) {
                _ = try await world.repo.recordFromReminderReturningReceipt(
                    medicationId: "m1", scheduledFor: Clock.plus(hours: 7), status: .taken, takenAt: Clock.noon,
                    operationID: operationID, idempotencyKey: key
                )
            }

            #expect(world.api.calls.first?.body["idempotencyKey"] as? String == key.raw)
            #expect(world.ledger.read().isEmpty, "a queued extra dose resolves no slot")
            // The queued entry is the one the undo withdraws by its key.
            #expect(await world.repo.withdrawQueuedTake(idempotencyKey: key.raw) == .withdrawn(mayHaveLanded: false))
        }

        @Test("a skip names its slot on the bulk route, however far ahead, and is never pinned")
        func oneTapSkip() async throws {
            for slot in [Clock.plus(hours: 2), Clock.plus(hours: 7)] {
                let sent = try await oneTap(policy: nil, slot: slot, status: .skipped)
                let writes = sent.calls.filter { $0.method == "POST" }
                #expect(writes.map(\.path) == ["/api/medications/intake/bulk"])
                let entry = try #require(writes.first).entry
                #expect(Clock.date(entry["scheduledFor"]) == slot)
                #expect(entry["forceSlotInstant"] == nil)
            }
        }

        @Test("a pin the caller chose stands under either policy")
        func callerPinStands() async throws {
            let other = Clock.plus(hours: -3)
            for policy in [BulkAheadSlotPolicy.scheduledForAsSent, .takeRule] {
                let sent = try await oneTap(policy: policy, slot: Clock.plus(hours: 7), callerPin: other)
                #expect(sent.calls.map(\.path) == ["/api/medications/intake/bulk"])
                #expect(try Clock.date(#require(sent.calls.first).entry["forceSlotInstant"]) == other)
            }
        }

        @Test("the way back: as sent, every slot goes out as scheduledFor alone on the bulk route")
        func asSent() async throws {
            for slot in [Clock.plus(hours: 2), Clock.plus(hours: 7)] {
                let sent = try await oneTap(policy: .scheduledForAsSent, slot: slot)
                #expect(sent.calls.map(\.path) == ["/api/medications/intake/bulk"])
                let entry = try #require(sent.calls.first).entry
                #expect(Clock.date(entry["scheduledFor"]) == slot)
                #expect(entry["forceSlotInstant"] == nil)
            }
        }
    }

    // MARK: - §3.1 the single answer's slot

    @Suite("1.49.0 §3.1 — the single route's slotInstant", .serialized)
    struct DoseWriteSingleSlot149Tests {
        @Test("the answer's slot is returned and noted in the shared ledger as an own write")
        func slotIsNoted() async throws {
            let canonical = Clock.plus(hours: -1)
            let world = try World { _ in
                Answers.single(scheduledFor: canonical, takenAt: Clock.noon, slotInstant: Answers.quoted(canonical))
            }
            defer { world.cleanUp() }

            let logged = try await world.repo.logIntakeReturningSlot(
                medicationId: "m1", scheduledFor: canonical.addingTimeInterval(45), takenAt: Clock.noon, skipped: false
            )

            #expect(logged.slot == .slot(canonical))
            #expect(logged.intake.status == .taken)
            let entries = world.ledger.read()
            #expect(entries.map(\.slotAt) == [canonical])
            #expect(entries.first?.origin == ResolvedDose.ownWriteOrigin)
            #expect(entries.first?.intakeId == "intake-1")
        }

        @Test("an extra dose answers slotInstant null: scheduledFor is the take time and no slot is noted")
        func extraDose() async throws {
            let world = try World { _ in
                Answers.single(scheduledFor: Clock.noon, takenAt: Clock.noon, slotInstant: "null")
            }
            defer { world.cleanUp() }

            let logged = try await world.repo.logIntakeReturningSlot(
                medicationId: "m1", scheduledFor: nil, takenAt: Clock.noon, skipped: false, extraDose: true
            )

            #expect(logged.slot == IntakeAnsweredSlot.noSlot)
            #expect(world.ledger.read().isEmpty)
            #expect(MedicationsStore.resolvedSlot(answered: logged.slot, namedSlot: true, rowScheduledAt: Clock.noon) == nil)
        }

        @Test("update path: a server before 1.49.0 names no slot, the ledger stays as it was and the row's slot stands")
        func olderServer() async throws {
            let slot = Clock.plus(hours: -1)
            let world = try World { _ in Answers.single(scheduledFor: slot, takenAt: Clock.noon, slotInstant: nil) }
            defer { world.cleanUp() }

            let logged = try await world.repo.logIntakeReturningSlot(
                medicationId: "m1", scheduledFor: slot, takenAt: Clock.noon, skipped: false
            )

            #expect(logged.slot == .unstated)
            #expect(world.ledger.read().isEmpty)
            #expect(MedicationsStore.resolvedSlot(answered: .unstated, namedSlot: true, rowScheduledAt: slot) == slot)
            #expect(MedicationsStore.resolvedSlot(answered: .unstated, namedSlot: false, rowScheduledAt: slot) == nil)
            #expect(MedicationsStore.resolvedSlot(answered: .slot(Clock.noon), namedSlot: false, rowScheduledAt: slot) == Clock.noon)
        }

        @Test("the wire row keeps its slot through a round trip")
        func wireRoundTrip() throws {
            for slot in [IntakeAnsweredSlot.unstated, IntakeAnsweredSlot.noSlot, .slot(Clock.noon)] {
                let row = MedicationIntakeWireDTO(id: "i", medicationId: "m", scheduledFor: Clock.noon, slot: slot)
                let data = try JSONEncoder.hlDefault.encode(row)
                let back = try JSONDecoder.hlDefault.decode(MedicationIntakeWireDTO.self, from: data)
                #expect(back.slot == slot)
            }
        }

        @MainActor
        @Test("the store notes the answered slot for the reminder completion, and none for an extra dose")
        func storeNotesAnsweredSlot() async throws {
            let canonical = Clock.plus(hours: -1)
            let world = try World { call in
                guard call.method == "POST" else { throw HLError.unknown("not stubbed: \(call.path)") }
                return Answers.single(scheduledFor: canonical, takenAt: Clock.noon, slotInstant: Answers.quoted(canonical))
            }
            defer { world.cleanUp() }
            let store = MedicationsStore(repo: world.repo, swr: nil)

            // No slot named: the server bound the take by its nearest-slot rule.
            let outcome = await store.logIntakeFree(medicationId: "m1", takenAt: Clock.noon, skipped: false)
            #expect(outcome == .success)
            #expect(store.allResolvedSlots.contains(.init(medicationId: "m1", scheduledAt: canonical)))

            world.api.answer { call in
                guard call.method == "POST" else { throw HLError.unknown("not stubbed: \(call.path)") }
                return Answers.single(scheduledFor: Clock.noon, takenAt: Clock.noon, slotInstant: "null")
            }
            let extraStore = MedicationsStore(repo: world.repo, swr: nil)
            let extra = await extraStore.logIntakeFree(
                medicationId: "m1", takenAt: Clock.noon, skipped: false, scheduledFor: Clock.plus(hours: 7)
            )
            #expect(extra == .success)
            #expect(extraStore.allResolvedSlots.isEmpty, "the named slot is still open")
        }
    }

    // MARK: - §3.4 resolved-slots

    @Suite("1.49.0 §3.4 — the window comes from resolved-slots behind its key", .serialized)
    struct DoseWriteResolvedSlots149Tests {
        static let window = """
        {"from":"2026-11-20T12:00:00.000Z","to":"2026-11-30T12:00:00.000Z","medications":[
          {"medicationId":"m1","family":"weekly","slots":[
            {"slotInstant":"2026-11-15T07:00:00.000Z","state":"taken","takenLate":false,"lateTakeCounts":true,
             "dueAt":"2026-11-15T06:00:00.000Z","overdueSince":"2026-11-15T08:00:00.000Z","missedAfter":"2026-11-16T07:00:00.000Z",
             "takenAt":"2026-11-15T07:05:00.000Z","takenVia":"WEB","intakeId":"i1","pinned":false},
            {"slotInstant":"2026-11-22T07:00:00.000Z","state":"skipped","takenAt":null,"takenVia":null,"intakeId":"i2","pinned":true},
            {"slotInstant":"2026-11-29T07:00:00.000Z","state":"upcoming","takenAt":null,"takenVia":null,"intakeId":null,"pinned":false},
            {"slotInstant":"2026-11-30T07:00:00.000Z","state":"some-future-word"},
            {"state":"taken"}
          ]},
          {"medicationId":"m2","family":"daily","slots":[
            {"slotInstant":"2026-11-22T08:00:00.000Z","state":"taken","takenAt":"2026-11-22T08:01:00.000Z","takenVia":"APP","intakeId":"i3","pinned":false}
          ]},
          {"medicationId":"m3","family":"none","slots":[]},
          {"family":"daily"}
        ]}
        """

        static let ledger = """
        {"from":"2026-11-19T00:00:00.000Z","to":"2026-11-29T00:00:00.000Z","rows":[
        {"kind":"slot","at":"2026-11-15T07:00:00.000Z","timeOfDay":"08:00","status":"taken_on_time","state":"taken"}]}
        """

        private static func at(_ raw: String) -> Date {
            ISO8601DateFormatter().date(from: raw)!
        }

        private static func suite() -> UserDefaults {
            UserDefaults(suiteName: "dose-write-149-\(UUID().uuidString)")!
        }

        @Test("the answer decodes; taken and skipped slots are resolved, an unknown state and a broken slot are not")
        func decodes() throws {
            let window = try JSONDecoder.hlDefault.decode(ResolvedSlotsWindow.self, from: Data(Self.window.utf8))
            #expect(window.medications.map(\.medicationId) == ["m1", "m2", "m3"])
            #expect(window.medications.first?.slots.count == 4, "the slot without an instant is dropped alone")
            #expect(window.resolvedSlots(of: "m1") == [Self.at("2026-11-15T07:00:00Z"), Self.at("2026-11-22T07:00:00Z")])
            #expect(window.resolvedSlots(of: "m3").isEmpty)
            #expect(window.resolvedSlots(of: "unknown").isEmpty)
            let skipped = try #require(window.medications.first?.slots.dropFirst().first)
            #expect(skipped.pinned)
            #expect(skipped.intakeId == "i2")
        }

        @Test("the key is remembered from the features list, and forgotten on a server change")
        func keyStore() {
            let defaults = Self.suite()
            #expect(!ResolvedSlotsRoute.isOpen(defaults: defaults), "never probed is closed")
            ResolvedSlotsRoute.record(["medication.dose-state", "medication.resolved-slots"], defaults: defaults)
            #expect(ResolvedSlotsRoute.isOpen(defaults: defaults))
            ResolvedSlotsRoute.record(["medication.dose-state"], defaults: defaults)
            #expect(!ResolvedSlotsRoute.isOpen(defaults: defaults), "a server that no longer lists it closes it")
            ResolvedSlotsRoute.record([ResolvedSlotsRoute.featureKey], defaults: defaults)
            ResolvedSlotsRoute.forget(defaults: defaults)
            #expect(!ResolvedSlotsRoute.isOpen(defaults: defaults))
        }

        @MainActor
        private func makeStore(open: Bool, _ answer: @escaping @Sendable (ScriptedAPI.Call) throws -> String)
            throws -> (MedicationsStore, ScriptedAPI)
        {
            let api = ScriptedAPI(answer)
            let store = try MedicationsStore(
                repo: MedicationsRepository(
                    api: api,
                    outbox: OutboxQueue(inMemory: true),
                    capabilitySuite: MedicationsRepository.checksDeletes
                ),
                swr: nil
            )
            let defaults = Self.suite()
            if open { ResolvedSlotsRoute.record([ResolvedSlotsRoute.featureKey], defaults: defaults) }
            store.beyondToday.routeDefaults = defaults
            return (store, api)
        }

        @MainActor
        @Test("with the key: one resolved-slots read for every medication, no dose-history, throttled")
        func oneReadBehindTheKey() async throws {
            let (store, api) = try makeStore(open: true) { call in
                guard call.path.hasSuffix("/resolved-slots") else { throw HLError.unknown("not stubbed: \(call.path)") }
                return Self.window
            }
            nonisolated(unsafe) var hooks = 0
            store.onIntakesDidChange = { hooks += 1 }
            let now = Self.at("2026-11-21T10:00:00Z")

            await store.refreshResolvedSlotsBeyondToday(for: ["m1", "m2", "m9"], force: true, now: now)

            #expect(api.calls.map(\.path) == ["/api/medications/resolved-slots"])
            #expect(Set(store.beyondToday.slots) == [
                .init(medicationId: "m1", scheduledAt: Self.at("2026-11-15T07:00:00Z")),
                .init(medicationId: "m1", scheduledAt: Self.at("2026-11-22T07:00:00Z")),
                .init(medicationId: "m2", scheduledAt: Self.at("2026-11-22T08:00:00Z"))
            ])
            #expect(hooks == 1)

            await store.refreshResolvedSlotsBeyondToday(for: ["m1", "m2", "m9"], now: now.addingTimeInterval(60))
            #expect(api.calls.count == 1, "throttled within five minutes")
            await store.refreshResolvedSlotsBeyondToday(for: ["m1"], force: true, now: now.addingTimeInterval(60))
            #expect(api.calls.count == 2)
            #expect(hooks == 1, "an unchanged window does not run the hook again")
            #expect(store.beyondToday.slots.count == 3, "a read for one medication keeps the others")
        }

        @MainActor
        @Test("a slot that is open again leaves the resolved set on the next read")
        func reopenedSlotLeaves() async throws {
            let reopened = Flag()
            let (store, _) = try makeStore(open: true) { _ in
                reopened.isOn
                    ? #"{"medications":[{"medicationId":"m1","slots":[{"slotInstant":"2026-11-22T07:00:00.000Z","state":"due"}]}]}"#
                    : Self.window
            }
            let now = Self.at("2026-11-21T10:00:00Z")
            await store.refreshResolvedSlotsBeyondToday(for: ["m1"], force: true, now: now)
            #expect(store.beyondToday.slots.count == 2)
            reopened.isOn = true
            await store.refreshResolvedSlotsBeyondToday(for: ["m1"], force: true, now: now)
            #expect(store.beyondToday.slots.isEmpty)
        }

        @MainActor
        @Test("update path: without the key the window is read per medication from dose-history, as before")
        func withoutTheKey() async throws {
            let (store, api) = try makeStore(open: false) { call in
                guard call.path.hasSuffix("/dose-history") else { throw HLError.unknown("not stubbed: \(call.path)") }
                return Self.ledger
            }
            await store.refreshResolvedSlotsBeyondToday(for: ["m1", "m2"], force: true, now: Self.at("2026-11-21T10:00:00Z"))

            #expect(api.calls.map(\.path) == [
                "/api/medications/m1/dose-history", "/api/medications/m2/dose-history"
            ])
            #expect(store.beyondToday.slots.contains(.init(medicationId: "m1", scheduledAt: Self.at("2026-11-15T07:00:00Z"))))
        }

        @MainActor
        @Test("the key is there but the route answers 404: the dose-history read takes over")
        func refusedRouteFallsBack() async throws {
            let (store, api) = try makeStore(open: true) { call in
                if call.path.hasSuffix("/resolved-slots") {
                    throw HLError.server(status: 404, code: "http.not_found", message: "Not found")
                }
                return Self.ledger
            }
            await store.refreshResolvedSlotsBeyondToday(for: ["m1"], force: true, now: Self.at("2026-11-21T10:00:00Z"))

            #expect(api.calls.map(\.path) == ["/api/medications/resolved-slots", "/api/medications/m1/dose-history"])
            #expect(store.beyondToday.slots == [.init(medicationId: "m1", scheduledAt: Self.at("2026-11-15T07:00:00Z"))])
        }

        @MainActor
        @Test("offline keeps what was known and asks nothing else")
        func offlineKeepsKnown() async throws {
            let (store, api) = try makeStore(open: true) { _ in throw HLError.offline }
            let known = MedicationReminderCompletion.ResolvedSlot(medicationId: "m1", scheduledAt: Self.at("2026-11-15T07:00:00Z"))
            store.beyondToday.slots = [known]
            await store.refreshResolvedSlotsBeyondToday(for: ["m1"], force: true, now: Self.at("2026-11-21T10:00:00Z"))

            #expect(api.calls.count == 1)
            #expect(store.beyondToday.slots == [known])
            #expect(store.beyondToday.readAt["m1"] == nil, "a failed read is not throttled")
        }
    }

    // MARK: - §3.6 delete of a row that is already gone

    @Suite("1.49.0 §3.6 — deleting an intake that is already gone is done", .serialized)
    struct DoseWriteDeleteGone149Tests {
        private static func row(_ id: String, status: IntakeStatus = .taken) -> MedicationIntake {
            MedicationIntake(
                id: id, medicationId: "m1", scheduledAt: Clock.plus(hours: -1), takenAt: status == .taken ? Clock.noon : nil, status: status
            )
        }

        /// Today's list as the server answers it; `status` is the last row's.
        private static func list(_ ids: String..., status: String = "taken") -> String {
            let rows = ids.map { id in
                let status = id == ids.last ? status : "taken"
                let takenAt = status == "taken" ? "\"\(Clock.iso(Clock.noon))\"" : "null"
                return #"{"id":"\#(id)","medicationId":"m1","scheduledAt":"\#(Clock.iso(Clock.plus(hours: -1)))","#
                    + #""takenAt":\#(takenAt),"status":"\#(status)"}"#
            }
            return "[" + rows.joined(separator: ",") + "]"
        }

        @MainActor
        private func makeStore(todayAfter: String) throws -> (MedicationsStore, ScriptedAPI) {
            let api = ScriptedAPI { call in
                if call.method == "DELETE" {
                    throw HLError.server(
                        status: 409, code: IntakeUndoPrecondition.changedSinceSeenCode, message: "changed"
                    )
                }
                if call.path.hasSuffix("/api/medications/intake") { return todayAfter }
                throw HLError.unknown("not stubbed: \(call.path)")
            }
            let store = try MedicationsStore(
                repo: MedicationsRepository(
                    api: api,
                    outbox: OutboxQueue(inMemory: true),
                    capabilitySuite: MedicationsRepository.checksDeletes
                ),
                swr: nil
            )
            store.todayIntakes = [Self.row("gone"), Self.row("other")]
            return (store, api)
        }

        @MainActor
        @Test("409 changedSinceSeen and the row is no longer in today's list: success, the list follows the server")
        func rowIsGone() async throws {
            let other = """
            [{"id":"other","medicationId":"m1","scheduledAt":"\(Clock.iso(Clock.plus(hours: -1)))",
              "takenAt":"\(Clock.iso(Clock.noon))","status":"taken"}]
            """
            let (store, _) = try makeStore(todayAfter: other)
            nonisolated(unsafe) var hooks = 0
            store.onIntakesDidChange = { hooks += 1 }

            let outcome = await store.deleteIntake(
                medicationId: "m1", eventId: "gone", seen: SeenIntake(takenAt: nil, skipped: false, syncVersion: 2)
            )

            #expect(outcome == .success)
            #expect(store.todayIntakes.map(\.id) == ["other"])
            #expect(store.error == nil)
            #expect(hooks == 1)
        }

        @MainActor
        @Test("409 changedSinceSeen and the row is still there: nothing was undone, the notice says so")
        func rowIsStillThere() async throws {
            let (store, _) = try makeStore(todayAfter: Self.list("gone", "other"))

            let outcome = await store.deleteIntake(
                medicationId: "m1", eventId: "gone", seen: SeenIntake(takenAt: nil, skipped: false, syncVersion: 2)
            )

            #expect(outcome == .failed(IntakeUndoPrecondition.changedSinceSeenNotice))
            #expect(store.error == IntakeUndoPrecondition.changedSinceSeenNotice)
            #expect(store.todayIntakes.map(\.id) == ["gone", "other"])
        }

        /// The answer was on its way when the person marked another dose: it
        /// does not know that mark and must not take it off the screen.
        @MainActor
        @Test("another dose marked while today is read after the 409 stays as marked", arguments: [true, false])
        func anotherMarkDuringTheRead(isGone: Bool) async throws {
            let (store, api) = try makeStore(todayAfter: "[]")
            store.todayIntakes = [Self.row("gone"), Self.row("other", status: .pending)]
            let list = isGone ? Self.list("other", status: "pending") : Self.list("gone", "other", status: "pending")
            api.answer { call in
                if call.method == "DELETE" {
                    throw HLError.server(status: 409, code: IntakeUndoPrecondition.changedSinceSeenCode, message: "changed")
                }
                DispatchQueue.main.sync {
                    MainActor.assumeIsolated {
                        store.bumpMutationGeneration()
                        store.todayIntakes = store.todayIntakes.map { $0.id == "other" ? Self.row("other") : $0 }
                    }
                }
                return list
            }

            let outcome = await store.deleteIntake(
                medicationId: "m1", eventId: "gone", seen: SeenIntake(takenAt: nil, skipped: false, syncVersion: 2)
            )

            #expect(outcome == (isGone ? .success : .failed(IntakeUndoPrecondition.changedSinceSeenNotice)))
            #expect(store.todayIntakes.first { $0.id == "other" }?.status == .taken)
            #expect(store.todayIntakes.contains { $0.id == "gone" } == !isGone)
        }

        @MainActor
        @Test("a row of another day cannot be judged from today's list: the notice stands and nothing is read")
        func rowOfAnotherDay() async throws {
            let (store, api) = try makeStore(todayAfter: "[]")

            let outcome = await store.deleteIntake(
                medicationId: "m1", eventId: "history-row", seen: SeenIntake(takenAt: nil, skipped: false, syncVersion: 2)
            )

            #expect(outcome == .failed(IntakeUndoPrecondition.changedSinceSeenNotice))
            #expect(api.calls.filter { $0.method == "GET" }.isEmpty)
        }
    }
#endif
