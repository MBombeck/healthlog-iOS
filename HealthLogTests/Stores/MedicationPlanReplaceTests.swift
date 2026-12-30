import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// #283: the write that replaces a whole plan. It goes out only over the
/// rows the person saw, for the account that saw them, and never later. Drives
/// the real `APIClient` through `MockURLProtocol`.
@MainActor
@Suite("A plan is replaced only over the rows the person saw", .serialized, .mockURLSession)
struct MedicationPlanReplaceTests {
    private final class Server: @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [String] = []
        /// The evening time as the server has it at each read of the medication.
        private var evenings: [String]
        private let putFails: Bool
        private let duringRead: (@Sendable (Int) -> Void)?

        init(evenings: [String], putFails: Bool = false, duringRead: (@Sendable (Int) -> Void)? = nil) {
            self.evenings = evenings
            self.putFails = putFails
            self.duringRead = duringRead
        }

        var writes: [String] {
            lock.withLock { calls }.filter { !$0.hasPrefix("GET") }
        }

        var reads: Int {
            lock.withLock { calls }.count { $0 == "GET /api/medications/m" }
        }

        func install() {
            MockURLProtocol.install { [self] request in
                let call = "\(request.httpMethod ?? "") \(request.url?.path ?? "")"
                let (evening, read) = lock.withLock { () -> (String, Int) in
                    calls.append(call)
                    let read = calls.count { $0 == "GET /api/medications/m" }
                    return (evenings[min(max(read, 1), evenings.count) - 1], read)
                }
                let body: String
                switch call {
                case "GET /api/medications/m":
                    duringRead?(read)
                    body = MedicationPlanReplaceTests.row(evening: evening)
                case "PUT /api/medications/m":
                    if putFails { throw URLError(.notConnectedToInternet) }
                    body = MedicationPlanReplaceTests.row(evening: "21:00")
                default:
                    body = "[]"
                }
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"data":\#(body)}"#.utf8)
                )
            }
        }
    }

    private nonisolated static func row(evening: String) -> String {
        #"""
        {"id":"m","name":"Test","dose":"5 mg","active":true,"notificationsEnabled":true,"trackIntake":true,"schedules":[
        {"windowStart":"08:00","windowEnd":"08:00","timesOfDay":["08:00"],"rrule":"FREQ=WEEKLY;BYDAY=MO","scheduleType":"SCHEDULED"},
        {"windowStart":"\#(evening)","windowEnd":"\#(evening)","timesOfDay":["\#(evening)"],"rrule":"FREQ=WEEKLY;BYDAY=SA",
         "scheduleType":"SCHEDULED"}]}
        """#
    }

    private func make() throws -> (store: MedicationsStore, outbox: OutboxQueue) {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!, cfAccessClientID: nil, cfAccessClientToken: nil,
            bundleID: "dev.healthlog.app", appVersion: "0.1.0", buildNumber: "1"
        )
        let client = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
        let outbox = try OutboxQueue(inMemory: true)
        return (MedicationsStore(repo: MedicationsRepository(api: client, outbox: outbox)), outbox)
    }

    /// The change every case makes: the evening dose at nine.
    private func change(_ plan: MedicationPlanRows) throws -> MedicationPlanChange {
        var edit = try #require(MedicationPlanRowEdit(plan.rows[1]))
        edit.times = [TimeOfDay(hour: 21, minute: 0)]
        return .edit(index: 1, edit)
    }

    @Test("the plan is as it was opened: one PUT, and today is read again without the old dose")
    func unchangedPlan() async throws {
        let (store, _) = try make()
        let server = Server(evenings: ["20:00"])
        server.install()
        let opened = try await store.planRows(id: "m")
        // What the medication list still offers when the editor was opened there.
        store._testForceSet(todayIntakes: [
            MedicationIntake(id: "old", medicationId: "m", scheduledAt: .now.addingTimeInterval(3600), takenAt: nil, status: .pending)
        ])

        let answer = try await store.replacePlan(opened.applying(change(opened)), over: opened)

        #expect(server.writes == ["PUT /api/medications/m"])
        #expect(server.reads == 2, "read once more right before the write")
        #expect(answer.rows[1].timesOfDay == ["21:00"])
        for _ in 0 ..< 500 where !store.todayIntakes.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(store.todayIntakes.isEmpty, "the store reads today itself, whoever opened the editor")
    }

    @Test("changed elsewhere meanwhile: no PUT, and the page gets the plan as it is now")
    func changedElsewhere() async throws {
        let (store, _) = try make()
        let server = Server(evenings: ["20:00", "19:00"])
        server.install()
        let model = MedicationPlanRowsModel()
        await model.load("m", store: store)
        let opened = try #require(model.plan)

        let sentence = try await model.write(change(opened))

        #expect(server.writes.isEmpty)
        #expect(sentence?.isEmpty == false)
        #expect(model.plan?.rows[1].timesOfDay == ["19:00"])
        await #expect(throws: HLError.writeConflictUnresolved("medications.plan")) {
            try await store.replacePlan(opened.applying(change(opened)), over: opened)
        }
        #expect(server.writes.isEmpty)
    }

    @Test("no connection: the write fails and nothing waits to be sent later")
    func offline() async throws {
        let (store, outbox) = try make()
        let server = Server(evenings: ["20:00"], putFails: true)
        server.install()
        let model = MedicationPlanRowsModel()
        await model.load("m", store: store)
        let opened = try #require(model.plan)

        let sentence = try await model.write(change(opened))

        #expect(sentence == MedicationPlanRowsModel.sentence(HLError.offline))
        #expect(model.plan == opened)
        #expect(await outbox.snapshot.isEmpty)
    }

    @Test("signed out between the read and the write: no PUT")
    func signedOutInBetween() async throws {
        let (store, _) = try make()
        // The second read is the one right before the write.
        let server = Server(evenings: ["20:00"]) { read in
            guard read == 2 else { return }
            DispatchQueue.main.sync { MainActor.assumeIsolated { store.clearOnLogout() } }
        }
        server.install()
        let opened = try await store.planRows(id: "m")

        await #expect(throws: (any Error).self) {
            try await store.replacePlan(opened.applying(change(opened)), over: opened)
        }
        #expect(server.reads == 2)
        #expect(server.writes.isEmpty)
        #expect(store.medications.isEmpty)
    }
}

// swiftlint:enable force_unwrapping
