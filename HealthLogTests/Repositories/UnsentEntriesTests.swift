import Foundation
@testable import HealthLog
import SwiftData
import Synchronization
import Testing

/// **#390**: readings and moods an older build set aside, and whatever was
/// changed on them since. Nothing goes out or away without a choice.
@Suite("Unsent readings and moods", .serialized)
struct UnsentEntriesTests {
    private static let owner = KeptDoseTests.owner
    private static let time = Date(timeIntervalSince1970: 1_798_182_000)

    /// Takes readings and moods, one per instant, and corrections by id.
    private final class Server: APIClientProtocol, Sendable {
        struct Call: Equatable {
            let method: String
            let path: String
            let value: Double?
        }

        let calls = Mutex<[Call]>([])
        let refuses = Mutex<String?>(nil)

        var sent: [Call] {
            calls.withLock { $0 }
        }

        func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
            let body = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let value = body?["value"] as? Double
            calls.withLock { $0.append(.init(method: request.method.rawValue, path: request.path, value: value)) }
            if let code = refuses.withLock({ $0 }) { throw HLError.server(status: 409, code: code, message: "") }
            let json = """
            {"id":"srv-1","type":"\(body?["type"] as? String ?? "WEIGHT")","value":\(value ?? 80),"unit":"kg",
            "measuredAt":"2026-12-25T07:20:00.000Z","source":"MANUAL"}
            """
            return try JSONDecoder.hlDefault.decode(T.self, from: Data(json.utf8))
        }

        func sendVoid(_: APIRequest<EmptyPayload>) async throws {}

        func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
            throw HLError.unknown("not stubbed")
        }
    }

    private let server = Server()

    private func world() throws -> (outbox: OutboxQueue, replay: OutboxReplayService) {
        let outbox = try WAFixture.queue(on: OutboxStore.makeInMemory(), owner: Self.owner)
        let replay = OutboxReplayService(
            outbox: outbox,
            measurementsRepo: MeasurementsRepository(api: server, outbox: outbox),
            moodRepo: MoodRepository(api: server, outbox: outbox),
            medicationsRepo: MedicationsRepository(api: server, outbox: outbox),
            currentUserProvider: { Self.owner },
            attemptBackoff: 0
        )
        return (outbox, replay)
    }

    /// As 1.7.3 left it: set aside after 23 hours without a connection.
    private func setAside(
        _ kind: OutboxQueue.Operation.Kind, _ payload: some Encodable, entity: String?, in outbox: OutboxQueue,
        note: String = "unconfirmed:since=1798000000", owner: String = Self.owner
    ) async throws {
        let op = try OutboxQueue.Operation(
            kind: kind, payload: JSONEncoder.hlDefault.encode(payload), createdAt: Self.time, ownerUserID: owner, clientEntityId: entity
        )
        try await outbox.enqueue(op)
        try await outbox.markDeadLetter(id: op.id, lastError: note)
    }

    private static func weight(_ id: String = "local-1") -> HealthLog.Measurement {
        HealthLog.Measurement(id: id, kind: .weight, recordedAt: time, value: .scalar(80), source: .manual)
    }

    private static let correction = OutboxQueue.Payloads.UpdateMeasurement(id: "local-1", patch: .init(value: 78), kind: .weight)

    @Test("a reading of 1.7.3 is named with its value, time and reason, and nothing sends it")
    func namedAndKept() async throws {
        let (outbox, replay) = try world()
        try await setAside(.createMeasurement, Self.weight(), entity: nil, in: outbox)
        let entry = try #require(await outbox.unsentEntries().first)
        #expect(entry.content == .reading(Self.weight()))
        #expect(entry.at == Self.time)
        #expect(entry.reason == .waitedTooLong)
        await replay.runOnce()
        #expect(server.sent.isEmpty)
        #expect(await outbox.unsentEntries() == [entry])
    }

    @Test(
        "a corrected reading is one entry with the corrected value; sent, it is created first and corrected after",
        arguments: [true, false]
    )
    func correctedReading(correctionIsSetAside: Bool) async throws {
        let (outbox, replay) = try world()
        try await setAside(.createMeasurement, Self.weight(), entity: "local-1", in: outbox)
        if correctionIsSetAside {
            try await setAside(.updateMeasurement, Self.correction, entity: "local-1", in: outbox, note: "refused")
        } else {
            // Out of retries, but not swept yet.
            try await outbox.enqueue(.init(
                kind: .updateMeasurement, payload: JSONEncoder.hlDefault.encode(Self.correction), attempts: 8,
                ownerUserID: Self.owner, clientEntityId: "local-1"
            ))
        }
        let entries = await outbox.unsentEntries()
        #expect(entries.count == 1)
        guard case let .reading(shown) = entries.first?.content else { return #expect(Bool(false)) }
        #expect(shown.value == .scalar(78))

        try await outbox.resendUnsent(entries.map(\.id))
        await replay.runOnce()
        await replay.runOnce()
        let calls = server.sent
        #expect(calls.map(\.value) == [80, 78])
        #expect(calls.last?.path == "/api/measurements/srv-1", "the correction finds the row the server made")
        #expect(await outbox.unsentEntries().isEmpty)
        #expect(await outbox.snapshot.isEmpty)
    }

    @Test("a blood pressure is one entry with both values")
    func bloodPressure() async throws {
        let (outbox, _) = try world()
        let reading = HealthLog.Measurement(
            id: "local-1", kind: .bloodPressure, recordedAt: Self.time, value: .bloodPressure(systolic: 128, diastolic: 82), source: .manual
        )
        try await setAside(.createMeasurement, reading, entity: "local-1", in: outbox)
        try await setAside(
            .updateMeasurement,
            OutboxQueue.Payloads.UpdateMeasurement(id: "local-1", patch: .init(value: 130), kind: .bloodPressure, diastolicValue: 84),
            entity: "local-1", in: outbox, note: "refused"
        )
        guard case let .reading(shown) = await outbox.unsentEntries().first?.content else { return #expect(Bool(false)) }
        #expect(shown.value == .bloodPressure(systolic: 130, diastolic: 84))
    }

    @Test("discarded it is gone with its correction and never sent; undone, both stand as before")
    func discardAndBack() async throws {
        let (outbox, replay) = try world()
        try await setAside(.createMeasurement, Self.weight(), entity: "local-1", in: outbox)
        try await setAside(.updateMeasurement, Self.correction, entity: "local-1", in: outbox, note: "refused")
        let before = await outbox.unsentEntries()
        let gone = try await outbox.discardUnsent(#require(before.first).id)
        #expect(await outbox.deadLetterCount == 0)
        await replay.runOnce()
        #expect(server.sent.isEmpty)

        try await outbox.restore(gone)
        #expect(await outbox.unsentEntries() == before)
        #expect(await outbox.deadLetterCount == 2)
    }

    @Test("one at a time: the other entries stay")
    func oneAtATime() async throws {
        let (outbox, _) = try world()
        try await setAside(.createMeasurement, Self.weight("local-1"), entity: "local-1", in: outbox)
        try await setAside(.createMeasurement, Self.weight("local-2"), entity: "local-2", in: outbox)
        let entries = await outbox.unsentEntries()
        _ = try await outbox.discardUnsent(#require(entries.first).id)
        #expect(await outbox.unsentEntries().map(\.id) == [entries[1].id])
    }

    @Test("the server has a reading for that moment: the entry comes back and says so")
    func timeTaken() async throws {
        let (outbox, replay) = try world()
        try await setAside(.createMeasurement, Self.weight(), entity: "local-1", in: outbox)
        server.refuses.withLock { $0 = "measurement.duplicate_timestamp" }
        try await outbox.resendUnsent(outbox.unsentEntries().map(\.id))
        await replay.runOnce()
        #expect(await outbox.unsentEntries().map(\.reason) == [.timeTaken])
    }

    @Test("a mood is named; one the person deleted since, and one of another account, are not")
    func moods() async throws {
        let (outbox, _) = try world()
        let mood = MoodEntry(id: "local-7", recordedAt: Self.time, score: 4)
        try await setAside(.logMood, mood, entity: "local-7", in: outbox)
        try await setAside(.logMood, MoodEntry(id: "local-8", recordedAt: Self.time, score: 2), entity: "local-8", in: outbox)
        try await setAside(.deleteMood, OutboxQueue.Payloads.DeleteMood(id: "local-8"), entity: "local-8", in: outbox, note: "refused")
        try await setAside(
            .logMood,
            MoodEntry(id: "local-9", recordedAt: Self.time, score: 1),
            entity: "local-9",
            in: outbox,
            owner: "other"
        )
        #expect(await outbox.unsentEntries().map(\.content) == [.mood(mood)])
    }
}
