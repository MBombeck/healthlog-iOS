#if !SWIFT_PACKAGE
    import Foundation
    @testable import HealthLog
    import Testing

    /// **#316: the update of an installation that had paired a monitor.**
    ///
    /// The fixture is a database SpeziDevices 1.6.1 itself wrote, with four
    /// readings the package never deleted: 117/76 with pulse 68 on
    /// 14 December 2026 at 08:05, 128.5/80.5 without a clock, 16.0/10.7 kPa
    /// from a monitor whose clock was never set, and one the monitor marked as
    /// failed. It is what a phone holds when the update starts, and nothing in
    /// it says whether a reading was confirmed, discarded or never answered.
    @Suite("Readings the removed monitor pairing left behind (#316)")
    struct RetiredCuffHandoverTests {
        private actor Copies {
            private(set) var written: [HealthLog.Measurement] = []
            func add(_ measurement: HealthLog.Measurement) {
                written.append(measurement)
            }
        }

        private struct Refused: Error {}

        /// The time of the reading that has a clock, on this phone.
        private func clockTime() throws -> Date {
            try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 8, minute: 5)))
        }

        private func bloodPressure(_ systolic: Double, _ diastolic: Double, at date: Date) -> HealthLog.Measurement {
            HealthLog.Measurement(
                id: UUID().uuidString,
                kind: .bloodPressure,
                recordedAt: date,
                value: .bloodPressure(systolic: systolic, diastolic: diastolic),
                source: .appleHealth
            )
        }

        private func reading(_ systolic: Double, _ diastolic: Double, at date: Date) -> RetiredCuffReading {
            RetiredCuffReading(id: UUID(), systolic: systolic, diastolic: diastolic, pulse: nil, recordedAt: date)
        }

        /// The queue of a signed-in "user-a", with a key of its own.
        private func queue() async throws -> OutboxQueue {
            let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { "user-a" })
            await outbox.useCipher(OutboxPayloadCipher(keychain: InMemoryKeychain()))
            return outbox
        }

        /// The documents folder of that phone.
        private func installation(file: String = #filePath) throws -> URL {
            let fixture = URL(fileURLWithPath: file)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appending(path: "Fixtures/spezidevices-1.6.1-waiting-readings.sqlite")
            let folder = FileManager.default.temporaryDirectory.appending(path: "cuff-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: fixture, to: folder.appending(path: RetiredCuffStore.readingsFile))
            try Data().write(to: folder.appending(path: RetiredCuffStore.devicesFile))
            return folder
        }

        private func leftovers(in folder: URL) throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: folder.path)
        }

        private func queued(_ outbox: OutboxQueue) async throws -> [HealthKitBatchEntryDTO] {
            try await outbox.snapshot.flatMap { operation in
                try JSONDecoder.hlDefault.decode(HealthKitBatchPayload.self, from: operation.payload).entries
            }
        }

        // MARK: - What the update finds

        @Test("what nobody has is a question: nothing is queued or copied, and the files stay")
        func asksBeforeAnything() async throws {
            let folder = try installation()
            defer { try? FileManager.default.removeItem(at: folder) }
            let open = await RetiredCuffHandover.openReadings(in: folder) { _ in [[], [], []] }
            #expect(open.count == 3)
            #expect(try leftovers(in: folder).contains(RetiredCuffStore.readingsFile))
            // The next launch asks about the same ones.
            let again = await RetiredCuffHandover.openReadings(in: folder) { _ in [] }
            #expect(again == open)
        }

        @Test("a confirmed reading still in the database is neither asked for nor saved a second time")
        func confirmedReadingIsSettled() async throws {
            let folder = try installation()
            defer { try? FileManager.default.removeItem(at: folder) }
            let clock = try clockTime()
            // What the pairing saved to Apple Health: an id of its own.
            let copy = RetiredCuffHandover.readings(fromRows: [
                .init(id: "omron-bpm:7C1B:sys", value: 117, date: clock),
                .init(id: "omron-bpm:7C1B:dia", value: 76, date: clock),
                .init(id: "omron-bpm:7C1B:hr", value: 68, date: clock)
            ])
            let open = await RetiredCuffHandover.openReadings(in: folder) { _ in [[], copy] }
            #expect(open.count == 2)
            #expect(!open.contains { $0.recordedAt == clock })

            let outbox = try await queue()
            let copies = Copies()
            let saved = await RetiredCuffHandover.save(open, in: folder, outbox: outbox, owner: "user-a") { await copies.add($0) }
            #expect(saved)
            #expect(try await queued(outbox).allSatisfy { $0.startDate != clock })
            #expect(await copies.written.allSatisfy { $0.recordedAt != clock })
        }

        @Test("without a permission for Apple Health the record itself settles them, and the files go unasked")
        func recordSettlesEverything() async throws {
            let folder = try installation()
            defer { try? FileManager.default.removeItem(at: folder) }
            // The readings without a clock were saved the moment they arrived.
            let record = try RetiredCuffStore.waitingReadings(in: folder).map {
                bloodPressure($0.systolic, $0.diastolic, at: $0.recordedAt.addingTimeInterval(-0.4))
            }
            let open = await RetiredCuffHandover.openReadings(in: folder) { _ in [record, []] }
            #expect(open.isEmpty)
            #expect(try leftovers(in: folder).isEmpty)
        }

        @Test("while the record cannot be read there is no question and nothing goes")
        func unreadableRecord() async throws {
            let folder = try installation()
            defer { try? FileManager.default.removeItem(at: folder) }
            let open = await RetiredCuffHandover.openReadings(in: folder) { _ in throw Refused() }
            #expect(open.isEmpty)
            #expect(try RetiredCuffStore.waitingReadings(in: folder).count == 3)
        }

        @Test("the record is asked for the whole span of the readings")
        func span() async throws {
            let folder = try installation()
            defer { try? FileManager.default.removeItem(at: folder) }
            let times = try RetiredCuffStore.waitingReadings(in: folder).map(\.recordedAt)
            let first = try #require(times.min())
            let last = try #require(times.max())
            _ = await RetiredCuffHandover.openReadings(in: folder) { span in
                #expect(span.contains(first.addingTimeInterval(-60)) && span.contains(last.addingTimeInterval(60)))
                return []
            }
        }

        @Test("one entry settles one reading: of two equal ones in a row the other stays open")
        func oneEntryOneReading() throws {
            let clock = try clockTime()
            let first = reading(120, 80, at: clock)
            let second = reading(120, 80, at: clock.addingTimeInterval(50))
            let open = RetiredCuffHandover.unsettled([first, second], kept: [[bloodPressure(120, 80, at: second.recordedAt)]])
            #expect(open == [first])
            // The same entry in two places is still one entry.
            let entry = bloodPressure(120, 80, at: second.recordedAt)
            #expect(RetiredCuffHandover.unsettled([first, second], kept: [[entry], [entry]]) == [first])
        }

        @Test("another value or another time settles nothing", arguments: [
            (121.0, 80.0, 0.0), (120.0, 81.0, 0.0), (120.0, 80.0, 300.0), (120.0, 80.0, -300.0)
        ])
        func foreignEntry(systolic: Double, diastolic: Double, offset: TimeInterval) throws {
            let clock = try clockTime()
            let waiting = [reading(120, 80, at: clock)]
            let entry = bloodPressure(systolic, diastolic, at: clock.addingTimeInterval(offset))
            #expect(RetiredCuffHandover.unsettled(waiting, kept: [[entry]]) == waiting)
        }

        @Test("a confirmed reading that still waits for its upload counts as saved; other rows do not")
        func queuedReadingIsKnown() async throws {
            let clock = try clockTime()
            let outbox = try await queue()
            let known = reading(117, 76, at: clock)
            try await outbox.enqueueHealthKitBatch(
                known.entries,
                encoder: .hlBatch,
                idempotencyKey: "key",
                requiringCurrentOwner: "user-a"
            )
            let queuedReadings = await RetiredCuffHandover.queuedReadings(in: outbox)
            #expect(queuedReadings.count == 1)
            #expect(RetiredCuffHandover.unsettled([known], kept: [queuedReadings]).isEmpty)
            #expect(RetiredCuffHandover.readings(fromRows: [
                .init(id: "other:1:sys", value: 117, date: clock),
                .init(id: "other:1:dia", value: 76, date: clock)
            ]).isEmpty)
            #expect(RetiredCuffHandover.readings(fromRows: [.init(id: "omron-bpm:1:sys", value: 117, date: clock)]).isEmpty)
        }

        // MARK: - The record

        @Test("the record is read from the server, both halves over the whole span")
        func readsTheRecord() async throws {
            let clock = try clockTime()
            let api = StubAPIClient()
            await api.setHandler { request in
                let request = try #require(request as? APIRequest<MeasurementListWireResponse>)
                let query = Dictionary(uniqueKeysWithValues: request.query)
                #expect(query["from"] != nil && query["to"] != nil && query["sourceEq"] == nil)
                let isSystolic = query["type"] == "BLOOD_PRESSURE_SYS"
                return MeasurementListWireResponse(measurements: [MeasurementWireDTO(
                    id: isSystolic ? "s" : "d",
                    type: isSystolic ? .bloodPressureSystolic : .bloodPressureDiastolic,
                    value: isSystolic ? 117 : 76,
                    measuredAt: clock,
                    source: .appleHealth
                )])
            }
            let repo = try MeasurementsRepository(api: api, outbox: OutboxQueue(inMemory: true))
            let record = try await repo.bloodPressure(in: clock.addingTimeInterval(-60) ... clock.addingTimeInterval(60))
            #expect(RetiredCuffHandover.unsettled([reading(117, 76, at: clock)], kept: [record]).isEmpty)
        }

        @Test("a server that does not answer is no empty record")
        func recordUnavailable() async throws {
            let api = StubAPIClient()
            await api.setHandler { _ in throw Refused() }
            let repo = try MeasurementsRepository(api: api, outbox: OutboxQueue(inMemory: true))
            let clock = try clockTime()
            await #expect(throws: (any Error).self) { try await repo.bloodPressure(in: clock ... clock) }
        }

        // MARK: - The answer

        @Test("\"save\": every reading joins the queue, Apple Health gets its copy, and the files go")
        func saves() async throws {
            let folder = try installation()
            defer { try? FileManager.default.removeItem(at: folder) }
            let outbox = try await queue()
            let copies = Copies()
            let readings = try RetiredCuffStore.waitingReadings(in: folder)

            #expect(await RetiredCuffHandover.save(readings, in: folder, outbox: outbox, owner: "user-a") { await copies.add($0) })

            let operations = await outbox.snapshot
            #expect(operations.count == 3)
            #expect(operations.allSatisfy { $0.kind == .syncHealthKitSample && $0.ownerUserID == "user-a" })
            let rows = try await queued(outbox)
            #expect(rows.count == 7)
            #expect(rows.allSatisfy { $0.externalId.hasPrefix("omron-bpm:") && $0.deviceType == .other })

            let clock = try clockTime()
            let dated = rows.filter { $0.startDate == clock }
            #expect(Set(dated.map(\.value)) == [117, 76, 68])
            #expect(Set(dated.map { $0.externalId.split(separator: ":").last }) == ["sys", "dia", "hr"])
            #expect(await copies.written.map(\.kind) == [.bloodPressure, .pulse, .bloodPressure, .bloodPressure])
            #expect(try leftovers(in: folder).isEmpty)
        }

        @Test("a monitor clock that was never set gives way to the arrival; kPa becomes mmHg")
        func readsTheMonitor() throws {
            let folder = try installation()
            defer { try? FileManager.default.removeItem(at: folder) }
            let readings = try RetiredCuffStore.waitingReadings(in: folder)
            let fromKiloPascal = try #require(readings.last)
            #expect(abs(fromKiloPascal.systolic - 120) < 0.1)
            #expect(abs(fromKiloPascal.diastolic - 80.3) < 0.1)
            #expect(fromKiloPascal.pulse == nil)
            #expect(Calendar.current.component(.year, from: fromKiloPascal.recordedAt) == 2026)
        }

        @Test("the answer counts for the account that was asked: under another one the files stay")
        func refusedQueueKeepsTheDatabase() async throws {
            let folder = try installation()
            defer { try? FileManager.default.removeItem(at: folder) }
            // A session of its own: without a token the in-memory queue takes any owner.
            let outbox = try OutboxQueue(
                inMemory: true,
                currentOwnerProvider: { "user-b" },
                currentAuthTokenProvider: { "session-b" }
            )

            let readings = try RetiredCuffStore.waitingReadings(in: folder)
            #expect(await !RetiredCuffHandover.save(readings, in: folder, outbox: outbox, owner: "user-a") { _ in })

            #expect(await outbox.snapshot.isEmpty)
            #expect(try RetiredCuffStore.waitingReadings(in: folder).count == 3)
        }

        @Test("a save that ended before the files were gone sends the same ids again")
        func repeatsUnderTheSameIdentity() async throws {
            let first = try installation()
            let second = try installation()
            defer { [first, second].forEach { try? FileManager.default.removeItem(at: $0) } }
            var keys: [[String]] = []
            for folder in [first, second] {
                let outbox = try await queue()
                let readings = try RetiredCuffStore.waitingReadings(in: folder)
                #expect(await RetiredCuffHandover.save(readings, in: folder, outbox: outbox, owner: "user-a") { _ in })
                try await keys.append(outbox.snapshot.map(\.idempotencyKey).sorted() + queued(outbox).map(\.externalId).sorted())
            }
            #expect(keys[0] == keys[1])
        }

        @Test("Apple Health refusing the copy does not hold the reading back")
        func healthRefusal() async throws {
            let folder = try installation()
            defer { try? FileManager.default.removeItem(at: folder) }
            let outbox = try await queue()
            let readings = try RetiredCuffStore.waitingReadings(in: folder)
            #expect(await RetiredCuffHandover.save(readings, in: folder, outbox: outbox, owner: "user-a") { _ in throw Refused() })
            #expect(await outbox.snapshot.count == 3)
            #expect(try leftovers(in: folder).isEmpty)
        }

        @Test("a phone that never paired one has nothing to hand over")
        func nothingWaiting() async throws {
            let folder = FileManager.default.temporaryDirectory.appending(path: "cuff-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            // The record is not even read.
            let open = await RetiredCuffHandover.openReadings(in: folder) { _ in
                Issue.record("asked for the record")
                return []
            }
            #expect(open.isEmpty)
        }

        @Test("signing out drops the question, not the readings behind it")
        @MainActor
        func signOut() throws {
            let store = RetiredCuffQuestionStore()
            try store.ask(about: [reading(120, 80, at: clockTime())], owner: "user-a")
            #expect(store.owner == "user-a")
            store.clearOnLogout()
            #expect(store.readings.isEmpty && store.owner == nil)
        }

        @Test("the monitor's number format", arguments: [
            (UInt16(117), 117.0), (0xF505, 128.5), (0x100C, 120), (0x0FFF, -1)
        ])
        func decodesNumbers(bits: UInt16, value: Double) throws {
            #expect(try abs(#require(RetiredCuffReading.decode(bits)) - value) < 0.000_1)
        }

        @Test("the monitor's words for no value", arguments: [UInt16(0x07FE), 0x07FF, 0x0800, 0x0801, 0x0802])
        func decodesNoValue(bits: UInt16) {
            #expect(RetiredCuffReading.decode(bits) == nil)
        }
    }
#endif
