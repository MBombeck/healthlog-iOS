import Foundation
@testable import HealthLog
import Synchronization
import Testing

/// **A dose for a day before the medication was added** (HealthLog #2279).
///
/// The dose history leaves the slots of such a day out of `rows`, so they never
/// read as missed. The form found none and sent a dose taken on the minute as
/// an extra one. With `earlierSlots=true` the server names them.
@Suite("Dose history: slots from before the medication was added")
struct EarlierSlotsTests {
    private static let slot = ISO8601DateFormatter().date(from: "2026-12-23T13:00:00Z") ?? .distantPast

    /// Answers like the server: the slots only when asked for.
    private final class HistoryAPI: APIClientProtocol, Sendable {
        private let asked = Mutex<[[String: String]]>([])

        var queries: [[String: String]] {
            asked.withLock { $0 }
        }

        func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
            let query = Dictionary(request.query, uniquingKeysWith: { $1 })
            asked.withLock { $0.append(query) }
            let earlier = query["earlierSlots"] == "true"
                ? #","earlierSlots":[{"at":"2026-12-23T13:00:00.000Z","timeOfDay":"08:00"}]"# : ""
            let body = #"{"from":"2026-12-23T05:00:00.000Z","to":"2026-12-24T04:59:59.000Z","rows":[]\#(earlier)}"#
            return try JSONDecoder.hlDefault.decode(T.self, from: Data(body.utf8))
        }

        func sendVoid(_: APIRequest<EmptyPayload>) async throws {}

        func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
            throw HLError.unknown("not stubbed")
        }
    }

    @MainActor
    private func write(offersEarlier: Bool, api: HistoryAPI) async throws -> IntakeFormWrite {
        let store = try MedicationsStore(repo: MedicationsRepository(api: api, outbox: OutboxQueue(inMemory: true)))
        let slots = try #require(await store.daySlots(medicationId: "m", day: Self.slot, offersEarlier: offersEarlier))
        return IntakeFormWrite(
            attribution: .resolve(takenAt: Self.slot, day: .known(slots), skipped: false, countNear: true),
            takenAt: Self.slot, skipped: false, dose: "5 mg", configuredDose: "5 mg"
        )
    }

    @Test("with the key the dose counts for its slot")
    @MainActor
    func withKey() async throws {
        let api = HistoryAPI()
        let write = try await write(offersEarlier: true, api: api)
        #expect(api.queries.first?["earlierSlots"] == "true")
        #expect(write.scheduledFor == Self.slot)
        #expect(write.extraDose != true)
    }

    @Test("without the key nothing new is asked and the dose stays an extra one, as before")
    @MainActor
    func withoutKey() async throws {
        let api = HistoryAPI()
        let write = try await write(offersEarlier: false, api: api)
        #expect(api.queries.count == 1 && api.queries.first?["earlierSlots"] == nil)
        #expect(write.scheduledFor == nil)
        #expect(write.extraDose == true)
    }

    @Test("the key opens it, and only the key")
    func key() {
        let listed = ServerFeatureKeys.joined(["medication.dose-history-earlier-slots"])
        #expect(ServerFeatureKeys.isOpen(.doseHistoryEarlierSlots, in: listed))
        #expect(!ServerFeatureKeys.isOpen(.doseHistoryEarlierSlots, in: ServerFeatureKeys.joined(["medication.intake-backfill"])))
    }

    @Test("open rows and earlier slots stand in their order; a label that is no time is left out")
    func merged() {
        let ledger = MedicationDoseHistoryEnvelope(
            from: Self.slot, to: Self.slot,
            rows: [
                MedicationDoseHistoryRow(kind: "slot", at: Self.slot, timeOfDay: "14:00", statusRaw: "missed", stateRaw: "missed"),
                MedicationDoseHistoryRow(
                    kind: "slot", at: Self.slot.addingTimeInterval(60), timeOfDay: "14:01", statusRaw: "taken_on_time", stateRaw: "taken"
                )
            ],
            earlierSlots: [
                .init(at: Self.slot.addingTimeInterval(-3600), timeOfDay: "13:00"),
                .init(at: Self.slot.addingTimeInterval(-7200), timeOfDay: "?")
            ]
        )
        #expect(IntakeSlotAttribution.openDaySlots(ledger).map(\.time) == [
            TimeOfDay(hour: 13, minute: 0), TimeOfDay(hour: 14, minute: 0)
        ])
    }
}
