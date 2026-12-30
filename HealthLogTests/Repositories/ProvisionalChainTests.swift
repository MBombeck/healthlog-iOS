import Foundation
@testable import HealthLog
import SwiftData
import Synchronization
import Testing

/// What is written on a record before the server knows it. The record stands in
/// the app under an id only this phone has; an edit, a delete or a value made on
/// it has to reach the row its create became, and nothing may ever be sent under
/// the phone's id.
@Suite("Writes on a record made offline", .serialized, .isolatedSkipRegister, .mockURLSession)
struct ProvisionalChainTests {
    /// Every kind of record with a follow-up: what is written, and where the
    /// server must hear it.
    enum Chain: String, CaseIterable, Sendable {
        case metricValue, metricEdit, valueEdit, valueDelete
        case markerReading, markerEdit, readingEdit, readingDelete
        case episodeDay, episodeResolve, episodeDeleteAndUndo
        case allergyEdit, familyDelete

        private static let valueEditRequests = [
            "POST /api/custom-metrics", "POST /api/custom-metrics/srv-1/entries",
            "PATCH /api/custom-metrics/srv-1/entries/srv-2"
        ]
        private static let episodeUndoRequests = [
            "POST /api/illness/episodes", "DELETE /api/illness/episodes/srv-1",
            "POST /api/illness/episodes/srv-1/restore"
        ]

        var expected: [String] {
            switch self {
            case .metricValue: ["POST /api/custom-metrics", "POST /api/custom-metrics/srv-1/entries"]
            case .metricEdit: ["POST /api/custom-metrics", "PATCH /api/custom-metrics/srv-1"]
            case .valueEdit: Self.valueEditRequests
            case .valueDelete: ["POST /api/custom-metrics/metric-9/entries", "DELETE /api/custom-metrics/metric-9/entries/srv-1"]
            case .markerReading: ["POST /api/biomarkers", "POST /api/labs"]
            case .markerEdit: ["POST /api/biomarkers", "PUT /api/biomarkers/srv-1"]
            case .readingEdit: ["POST /api/labs", "PUT /api/labs/srv-1"]
            case .readingDelete: ["POST /api/labs", "DELETE /api/labs/srv-1"]
            case .episodeDay: ["POST /api/illness/episodes", "POST /api/illness/episodes/srv-1/day-logs"]
            case .episodeResolve: ["POST /api/illness/episodes", "PATCH /api/illness/episodes/srv-1/resolve"]
            case .episodeDeleteAndUndo: Self.episodeUndoRequests
            case .allergyEdit: ["POST /api/allergies", "PATCH /api/allergies/srv-1"]
            case .familyDelete: ["POST /api/family-history", "DELETE /api/family-history/srv-1"]
            }
        }
    }

    private static let taken = "2026-12-24T08:00:00.000Z"

    /// The writes of `chain` in the order a person makes them. The first is the
    /// create, the others name the id it was given.
    private func steps(_ chain: Chain, on outbox: OutboxQueue) -> [@Sendable () async throws -> Void] {
        let api = WAFailingAPI(error: .offline)
        let id = "optimistic-0A1B"
        let metrics = CustomMetricsRepository(api: api, outbox: outbox)
        let labs = LabsRepository(api: api, outbox: outbox)
        let entry = CustomMetricEntryCreate(value: 41, measuredAt: Self.taken)
        let define: @Sendable () async throws -> Void = {
            _ = try await metrics.createMetric(CustomMetricCreate(name: "Grip", unit: "kg"), clientEntityId: id)
        }
        let mark: @Sendable () async throws -> Void = {
            _ = try await labs.createBiomarker(BiomarkerCreate(name: "Ferritin", unit: "ng/mL"), clientEntityId: id)
        }
        let read: @Sendable () async throws -> Void = {
            _ = try await labs.createLab(LabResultCreate(value: 5.4, takenAt: Self.taken), clientEntityId: id)
        }
        switch chain {
        case .metricValue:
            return [define, { _ = try await metrics.createEntry(metricID: id, entry, clientEntityId: "optimistic-2") }]
        case .metricEdit:
            return [define, { _ = try await metrics.updateMetric(id: id, CustomMetricPatch(name: "Grip left")) }]
        case .valueEdit:
            return [
                define,
                { _ = try await metrics.createEntry(metricID: id, entry, clientEntityId: "optimistic-2") },
                { _ = try await metrics.updateEntry(metricID: id, entryID: "optimistic-2", CustomMetricEntryPatch(value: 42)) }
            ]
        case .valueDelete:
            return [
                { _ = try await metrics.createEntry(metricID: "metric-9", entry, clientEntityId: id) },
                { try await metrics.deleteEntry(metricID: "metric-9", entryID: id) }
            ]
        case .markerReading:
            var body = LabResultCreate(value: 5.4, takenAt: Self.taken)
            body.biomarkerId = id
            let reading = body
            return [mark, { _ = try await labs.createLab(reading, clientEntityId: "optimistic-2") }]
        case .markerEdit:
            return [mark, { _ = try await labs.updateBiomarker(id: id, BiomarkerPatch(name: "Ferritin S")) }]
        case .readingEdit:
            return [read, { _ = try await labs.updateLab(id: id, LabResultPatch(value: 4.5)) }]
        case .readingDelete:
            return [read, { try await labs.deleteLab(id: id) }]
        case .episodeDay, .episodeResolve, .episodeDeleteAndUndo, .allergyEdit, .familyDelete:
            return recordSteps(chain, api: api, outbox: outbox, id: id)
        }
    }

    private func recordSteps(
        _ chain: Chain,
        api: WAFailingAPI,
        outbox: OutboxQueue,
        id: String
    ) -> [@Sendable () async throws -> Void] {
        let illness = IllnessRepository(api: api, outbox: outbox)
        let fallIll: @Sendable () async throws -> Void = {
            _ = try await illness.createEpisode(IllnessEpisodeCreate(label: "Flu", type: .infection), clientEntityId: id)
        }
        switch chain {
        case .episodeDay:
            return [fallIll, { _ = try await illness.upsertDayLog(episodeId: id, IllnessDayLogUpsert(date: "2026-12-24")) }]
        case .episodeResolve:
            return [fallIll, { _ = try await illness.resolveEpisode(id: id) }]
        case .episodeDeleteAndUndo:
            return [fallIll, { _ = try await illness.deleteEpisode(id: id) }, { _ = try await illness.restore(id: id) }]
        case .allergyEdit:
            let allergies = AllergiesRepository(api: api, outbox: outbox)
            return [
                { _ = try await allergies.create(AllergyCreate(substance: "Penicillin", category: .medication), clientEntityId: id) },
                { _ = try await allergies.update(id: id, AllergyPatch(note: .set("since childhood"))) }
            ]
        case .familyDelete:
            let family = FamilyHistoryRepository(api: api, outbox: outbox)
            return [
                { _ = try await family.create(FamilyHistoryCreate(relationship: .mother, condition: "Asthma"), clientEntityId: id) },
                { _ = try await family.delete(id: id) }
            ]
        default:
            return []
        }
    }

    private func write(_ steps: [@Sendable () async throws -> Void]) async {
        for step in steps {
            await #expect(throws: HLError.offline) { try await step() }
        }
    }

    @Test("offline create and follow-up both land, in order, under the server's id", arguments: Chain.allCases)
    func oneSession(chain: Chain) async throws {
        let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { WAFixture.owner })
        await write(steps(chain, on: outbox))
        let server = FakeRecordServer()
        server.install()
        await server.replay(outbox).runOnce()
        #expect(server.calls == chain.expected)
        #expect(!server.sawPhoneID)
        #expect(await outbox.snapshot.isEmpty)
        #expect(await outbox.deadLetterCount == 0)
    }

    @Test("a restart between the create and the follow-up changes nothing", arguments: Chain.allCases)
    func restart(chain: Chain) async throws {
        let container = try OutboxStore.makeInMemory()
        let before = WAFixture.queue(on: container)
        let steps = steps(chain, on: before)
        await write(Array(steps.prefix(1)))
        let after = WAFixture.queue(on: container)
        await write(Array(self.steps(chain, on: after).dropFirst()))
        let server = FakeRecordServer()
        server.install()
        await server.replay(WAFixture.queue(on: container)).runOnce()
        #expect(server.calls == chain.expected)
        #expect(!server.sawPhoneID)
    }

    @Test("a create the server cannot take yet holds its follow-ups back", arguments: Chain.allCases)
    func createHeld(chain: Chain) async throws {
        let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { WAFixture.owner })
        await write(steps(chain, on: outbox))
        let waiting = await outbox.snapshot.count
        let server = FakeRecordServer(failures: 4)
        server.install()
        let replay = server.replay(outbox)
        await replay.runOnce()
        #expect(Set(server.calls).count == 1, "only the create was tried")
        #expect(await outbox.snapshot.count == waiting)
        #expect(await outbox.deadLetterCount == 0)

        server.reset()
        await replay.runOnce()
        #expect(server.calls == chain.expected)
        #expect(!server.sawPhoneID)
        #expect(await outbox.snapshot.isEmpty)
    }

    @Test("a follow-up after the create has landed goes to the server's row")
    func afterLanding() async throws {
        let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { WAFixture.owner })
        let steps = steps(.readingEdit, on: outbox)
        await write(Array(steps.prefix(1)))
        let server = FakeRecordServer()
        server.install()
        let replay = server.replay(outbox)
        await replay.runOnce()
        await write(Array(steps.dropFirst()))
        await replay.runOnce()
        #expect(server.calls == Chain.readingEdit.expected)
        #expect(!server.sawPhoneID)
    }

    // MARK: - Known rows

    /// The row looks exactly like one 1.7.3 stored: stamped with the value's id
    /// while the metric's is asked for.
    @Test("an edit and a delete of a stored value address the metric and the value")
    func valuesOfAKnownMetric() async throws {
        let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { WAFixture.owner })
        let metrics = CustomMetricsRepository(api: WAFailingAPI(error: .offline), outbox: outbox)
        await write([
            { _ = try await metrics.updateEntry(metricID: "metric-1", entryID: "entry-1", CustomMetricEntryPatch(value: 2)) },
            { try await metrics.deleteEntry(metricID: "metric-1", entryID: "entry-2") }
        ])
        let server = FakeRecordServer()
        server.install()
        await server.replay(outbox).runOnce()
        #expect(server.calls == [
            "PATCH /api/custom-metrics/metric-1/entries/entry-1",
            "DELETE /api/custom-metrics/metric-1/entries/entry-2"
        ])
    }

    /// A metric and two of its values as 1.7.3 queued them without a connection:
    /// the metric without an id, the values stamped with the metric's.
    private func queuedByEarlierBuild(_ outbox: OutboxQueue, metric name: String, id: String, at start: Date) async throws {
        let encoder = JSONEncoder.hlDefault
        try await outbox.enqueue(.init(
            kind: .createCustomMetric,
            payload: encoder.encode(OutboxQueue.Payloads.CreateCustomMetric(body: CustomMetricCreate(name: name, unit: "kg"))),
            createdAt: start
        ))
        for (index, value) in [41.0, 42.0].enumerated() {
            try await outbox.enqueue(.init(
                kind: .createCustomMetricEntry,
                payload: encoder.encode(OutboxQueue.Payloads.CreateCustomMetricEntry(
                    metricID: id, body: CustomMetricEntryCreate(value: value, measuredAt: Self.taken)
                )),
                createdAt: start.addingTimeInterval(Double(index + 1)),
                clientEntityId: id
            ))
        }
    }

    @Test("update path: values of a metric defined offline under 1.7.3 reach the metric", arguments: [false, true])
    func metricOfEarlierBuild(restart: Bool) async throws {
        let container = try OutboxStore.makeInMemory()
        let outbox = WAFixture.queue(on: container)
        try await queuedByEarlierBuild(outbox, metric: "Grip", id: "optimistic-A", at: .now.addingTimeInterval(-60))
        // Another metric's value that 1.7.3 saw refused long ago belongs to nobody here.
        let old = try OutboxQueue.Operation(
            kind: .deleteCustomMetricEntry,
            payload: JSONEncoder.hlDefault.encode(OutboxQueue.Payloads.DeleteCustomMetricEntry(metricID: "optimistic-Z", entryID: "e")),
            createdAt: .now.addingTimeInterval(-3600)
        )
        try await outbox.enqueue(old)
        try await outbox.markDeadLetter(id: old.id, lastError: "404")

        let server = FakeRecordServer(failures: restart ? 4 : 0)
        server.install()
        await server.replay(outbox).runOnce()
        if restart {
            #expect(Set(server.calls) == ["POST /api/custom-metrics"], "the values wait for their metric")
            server.reset()
            await server.replay(WAFixture.queue(on: container)).runOnce()
        }
        #expect(server.calls == [
            "POST /api/custom-metrics", "POST /api/custom-metrics/srv-1/entries", "POST /api/custom-metrics/srv-1/entries"
        ])
        #expect(server.values == [41, 42])
        #expect(!server.sawPhoneID)
        #expect(await outbox.snapshot.isEmpty)
    }

    @Test("update path: values that could belong to either of two metrics are reported, never guessed and never stuck")
    func twoMetricsOfEarlierBuild() async throws {
        let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { WAFixture.owner })
        let start = Date.now.addingTimeInterval(-60)
        try await queuedByEarlierBuild(outbox, metric: "Grip", id: "optimistic-A", at: start)
        try await queuedByEarlierBuild(outbox, metric: "Plank", id: "optimistic-B", at: start.addingTimeInterval(10))
        let server = FakeRecordServer(knowsPhoneIDs: false)
        server.install()
        await server.replay(outbox).runOnce()
        #expect(await outbox.snapshot.isEmpty, "nothing hangs")
        #expect(await outbox.deadLetterCount == 4, "all four values are kept and reported")
        #expect(!server.calls.contains { $0.contains("/srv-") })
    }

    // MARK: - Blood pressure, one reading and two rows

    @Test("both values of a pair corrected before the sync reach both rows", arguments: [false, true])
    func pairCorrectedBeforeSync(restart: Bool) async throws {
        let container = try OutboxStore.makeInMemory()
        let outbox = WAFixture.queue(on: container)
        // The answer to the create was lost: the row may have landed, so the
        // correction waits behind it instead of changing it.
        let lost = MeasurementsRepository(api: WAFailingAPI(error: .network(.timeout)), outbox: outbox)
        let reading = Measurement(
            id: "local-1", kind: .bloodPressure, recordedAt: Date(timeIntervalSince1970: 1_800_000_000),
            value: .bloodPressure(systolic: 140, diastolic: 90), source: .manual
        )
        await #expect(throws: HLError.network(.timeout)) { _ = try await lost.create(reading) }
        let edited = Date(timeIntervalSince1970: 1_800_000_600)
        _ = try await lost.update(
            id: "local-1",
            patch: MeasurementPatch(value: 135, measuredAt: edited, diastolic: 85),
            kind: .bloodPressure
        )
        let server = FakeRecordServer()
        server.install()
        await server.replay(restart ? WAFixture.queue(on: container) : outbox).runOnce()
        #expect(server.calls == [
            "POST /api/measurements", "POST /api/measurements",
            "PUT /api/measurements/srv-1", "PUT /api/measurements/srv-2"
        ])
        #expect(server.values.suffix(2) == [135, 85])
        #expect(Set(server.times.suffix(2)).count == 1, "the pair keeps one time")
    }

    /// 1.7.3 sent the pair and left the correction, without the second id.
    /// `madeOffline`: queued on the phone's id, before the pair had landed.
    @Test(
        "update path: a correction of a pair that landed under 1.7.3 finds the second row",
        arguments: [true, false], [true, false]
    )
    func pairCorrectedByEarlierBuild(hasDiastolic: Bool, madeOffline: Bool) async throws {
        let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { WAFixture.owner })
        try await outbox.enqueue(.init(
            kind: .updateMeasurement,
            payload: JSONEncoder.hlDefault.encode(OutboxQueue.Payloads.UpdateMeasurement(
                id: madeOffline ? "local-1" : "srv-sys", patch: MeasurementPatch(value: 135),
                kind: .bloodPressure, diastolicValue: 85
            )),
            clientEntityId: madeOffline ? "srv-sys" : nil
        ))
        let changed = Mutex<[String]>([])
        MockURLProtocol.install { req in
            let at = "2026-12-20T08:00:00.000Z"
            func row(_ id: String, _ type: String, _ time: String) -> String {
                #"{"id":"\#(id)","type":"\#(type)","value":90,"unit":"mmHg","measuredAt":"\#(time)","source":"MANUAL"}"#
            }
            let path = req.url?.path ?? ""
            if req.httpMethod == "PUT" { changed.withLock { $0.append(path) } }
            let isList = path == "/api/measurements"
            let rows = [row("other", "BLOOD_PRESSURE_DIA", "2026-12-20T08:00:01.000Z")]
                + (hasDiastolic ? [row("srv-dia", "BLOOD_PRESSURE_DIA", at)] : [])
            let body = isList
                ? #"{"data":{"measurements":[\#(rows.joined(separator: ","))],"meta":{"total":\#(rows.count),"limit":100,"offset":0}}}"#
                : #"{"data":\#(row(String(path.split(separator: "/").last ?? ""), "BLOOD_PRESSURE_SYS", at))}"#
            return WAFixture.reply(req, 200, Data(body.utf8))
        }
        await WAFixture.replay(outbox: outbox).runOnce()
        #expect(changed.withLock { $0 } == (hasDiastolic ? ["/api/measurements/srv-sys", "/api/measurements/srv-dia"] : []))
        #expect(await outbox.deadLetterCount == (hasDiastolic ? 0 : 1), "never half sent")
        #expect(await outbox.snapshot.isEmpty)
    }

    @Test("a pair that landed in this session is corrected in both rows from its phone id")
    func pairCorrectedAfterLanding() async throws {
        let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { WAFixture.owner })
        let server = FakeRecordServer()
        server.install()
        let live = MeasurementsRepository(api: WAFixture.api(), outbox: outbox)
        _ = try await live.create(Measurement(
            id: "local-1", kind: .bloodPressure, recordedAt: Date(timeIntervalSince1970: 1_800_000_000),
            value: .bloodPressure(systolic: 140, diastolic: 90), source: .manual
        ))
        _ = try await live.update(id: "local-1", patch: MeasurementPatch(value: 135, diastolic: 85), kind: .bloodPressure)
        #expect(server.calls.suffix(2) == ["PUT /api/measurements/srv-1", "PUT /api/measurements/srv-2"])
        #expect(server.values.suffix(2) == [135, 85])
    }

    @Test("a phone id is replaced wherever a payload names it, and only there")
    func retargeting() throws {
        let payload = Data(#"{"metricID":"optimistic-1","entryID":"optimistic-12","note":"optimistic-1 of 2"}"#.utf8)
        let moved = try #require(ProvisionalReference.retargeted(
            payload, kind: .updateCustomMetricEntry, from: "optimistic-1", to: "srv-1"
        ))
        #expect(String(bytes: moved, encoding: .utf8)
            == #"{"metricID":"srv-1","entryID":"optimistic-12","note":"optimistic-1 of 2"}"#)
        #expect(ProvisionalReference.first(in: payload) == "optimistic-1")
        #expect(ProvisionalReference.first(in: Data(#"{"id":"srv-1"}"#.utf8)) == nil)
        // A reading's own id is its `externalId`; under the same key it stays.
        #expect(ProvisionalReference.retargeted(
            Data(#"{"id":"local-1"}"#.utf8), kind: .createMeasurement, from: "local-1", to: "srv-1"
        ) == nil)
    }
}
