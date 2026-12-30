import Foundation
@testable import HealthLog
import Synchronization
import Testing

/// Numbers every create `srv-1`, `srv-2`, … and answers in the shape of the route.
/// Like the real one it keeps one reading and one mood per instant.
final class FakeRecordServer: Sendable {
    private struct State {
        var calls: [String] = []
        var bodies: [String] = []
        var values: [Double] = []
        var times: [String] = []
        var created = 0
        var failures: Int
        var instants: Set<String> = []
    }

    private let state: Mutex<State>
    private let knowsPhoneIDs: Bool

    /// `knowsPhoneIDs: false`: a route with an id of the phone answers 404.
    init(failures: Int = 0, knowsPhoneIDs: Bool = true) {
        state = Mutex(State(failures: failures))
        self.knowsPhoneIDs = knowsPhoneIDs
    }

    var calls: [String] {
        state.withLock { $0.calls }
    }

    /// The values the server took, in the order they came.
    var values: [Double] {
        state.withLock { $0.values }
    }

    var times: [String] {
        state.withLock { $0.times }
    }

    var sawPhoneID: Bool {
        state.withLock { state in
            state.calls.contains { $0.contains("/optimistic-") || $0.contains("/local-") }
                || state.bodies.contains { $0.contains("\"optimistic-") }
        }
    }

    func reset() {
        state.withLock { $0 = State(failures: 0) }
    }

    func install() {
        MockURLProtocol.install { [self] req in
            let path = req.url?.path ?? ""
            let method = req.httpMethod ?? ""
            let body = req.waBody
            let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
            let (status, id): (Int, String) = state.withLock { state in
                state.calls.append("\(method) \(path)")
                state.bodies.append(String(bytes: body, encoding: .utf8) ?? "")
                if state.failures > 0 {
                    state.failures -= 1
                    return (503, "")
                }
                if !knowsPhoneIDs, path.contains("/optimistic-") || path.contains("/local-") { return (404, "") }
                let creates = method == "POST" && !path.hasSuffix("/restore") && !path.hasSuffix("/day-logs")
                if creates, let instant = (json["measuredAt"] ?? json["moodLoggedAt"]) as? String, !path.hasSuffix("/entries"),
                   !state.instants.insert("\(path)|\(json["type"] as? String ?? "")|\(instant)").inserted
                {
                    return (409, "")
                }
                if let value = json["value"] as? Double { state.values.append(value) }
                if let time = json["measuredAt"] as? String { state.times.append(time) }
                if creates { state.created += 1 }
                return (200, creates ? "srv-\(state.created)" : String(path.split(separator: "/").last ?? ""))
            }
            guard status == 200 else {
                return WAFixture.reply(req, status, Data(#"{"data":null,"error":"refused"}"#.utf8))
            }
            var answer = json
            answer["id"] = id
            answer["type"] = json["type"] ?? (path.contains("measurements") ? "BLOOD_PRESSURE_SYS" : "INFECTION")
            answer["value"] = json["value"] ?? 1
            answer["unit"] = json["unit"] ?? "mmHg"
            answer["measuredAt"] = json["measuredAt"] ?? "2026-12-24T08:00:00.000Z"
            answer["deleted"] = true
            answer["customMetricId"] = "srv-1"
            answer["analyte"] = "Ferritin"
            answer["takenAt"] = "2026-12-24T08:00:00.000Z"
            answer["name"] = json["name"] ?? "Name"
            answer["mood"] = json["mood"] ?? "GUT"
            answer["moodLoggedAt"] = json["moodLoggedAt"] ?? "2026-12-24T08:00:00.000Z"
            for key in ["createdAt", "updatedAt"] {
                answer[key] = "2026-12-24T08:00:00.000Z"
            }
            return try WAFixture.reply(req, 200, JSONSerialization.data(withJSONObject: ["data": answer]))
        }
    }

    func replay(
        _ outbox: OutboxQueue,
        clock: @escaping @Sendable () -> Date = Date.init,
        discards: C4Discards = C4Discards()
    ) -> OutboxReplayService {
        let api = WAFixture.api()
        return OutboxReplayService(
            outbox: outbox,
            measurementsRepo: MeasurementsRepository(api: api, outbox: outbox),
            moodRepo: MoodRepository(api: api, outbox: outbox),
            medicationsRepo: MedicationsRepository(api: api, outbox: outbox),
            labsRepo: LabsRepository(api: api, outbox: outbox),
            illnessRepo: IllnessRepository(api: api, outbox: outbox),
            allergiesRepo: AllergiesRepository(api: api, outbox: outbox),
            familyHistoryRepo: FamilyHistoryRepository(api: api, outbox: outbox),
            customMetricsRepo: CustomMetricsRepository(api: api, outbox: outbox),
            currentUserProvider: { WAFixture.owner },
            attemptBackoff: 0,
            clock: clock,
            onDiscarded: { notices in discards.add(notices) }
        )
    }
}
