import Foundation
@testable import HealthLog
import Observation
import Testing

// swiftlint:disable force_unwrapping

/// **A reload that brings nothing new redraws no cycle card (Alex, 29 Nov 2026:
/// "die Zyklus-Karte ruckelt").**
///
/// The cycle card on the Insights overview, the cycle dial in its score row
/// and the cycle page each start `CycleStore.load()` when they appear, and the
/// page again on every return to the foreground. An `@Observable` property
/// reports no change when the same Equatable value is written again, so most
/// of a reload is quiet. Not the forecast of an account the server sends none
/// for: the load cleared it and the device wrote the same forecast back, two
/// changes on every reload, each one rebuilding the card, the dial and the
/// whole cycle page with its calendar and charts.
///
/// The measure is the number of the store's surface properties that report a
/// change during a second, identical load. Before the fix (measured 29 Nov
/// 2026): 0 with a server forecast, 2 without one (`prediction`,
/// `predictionProvenance`). After it: 0 in both.
@MainActor
@Suite("Cycle store: a reload with the same answer changes nothing", .serialized, .mockURLSession)
struct CycleStoreQuietReloadTests {
    /// Everything the cycle card, the dial and the cycle page read, except
    /// `isLoading`, which only the page's footer reads (its own leaf).
    static let surfaceProperties: [(name: String, read: (CycleStore) -> Void)] = [
        ("calendar", { _ = $0.calendar }),
        ("loadedWindow", { _ = $0.loadedWindow }),
        ("cycles", { _ = $0.cycles }),
        ("stats", { _ = $0.stats }),
        ("profile", { _ = $0.profile }),
        ("isDisabled", { _ = $0.isDisabled }),
        ("lastError", { _ = $0.lastError }),
        ("verdict", { _ = $0.verdict }),
        ("verdictIsRestored", { _ = $0.verdictIsRestored }),
        ("prediction", { _ = $0.prediction }),
        ("predictionProvenance", { _ = $0.predictionProvenance }),
        ("offlinePrediction", { _ = $0.offlinePrediction })
    ]

    @Test("an identical second load reports no change to any property a cycle surface reads")
    func identicalReloadIsQuiet() async throws {
        let store = try await makeStore(prediction: true)
        await store.load()
        #expect(store.verdict?.verdict.dayOfCycle == 9, "the first load did not land")
        #expect(store.cycles.count == 2)

        let changed = await changedProperties(during: { await store.load() }, of: store)
        print("CYCLE-RELOAD changed on an identical reload: \(changed.count) \(changed)")
        #expect(changed.isEmpty, "an identical reload changed \(changed)")
    }

    /// Without a server forecast the device fills one in; computed again from
    /// the same data, it is the same forecast and changes nothing either.
    @Test("an identical reload without a server forecast is quiet too")
    func identicalReloadWithDeviceForecastIsQuiet() async throws {
        let store = try await makeStore(prediction: false)
        await store.load()
        let changed = await changedProperties(during: { await store.load() }, of: store)
        print("CYCLE-RELOAD changed without server forecast: \(changed.count) \(changed)")
        #expect(changed.isEmpty, "an identical reload changed \(changed)")
    }

    /// The other side: a new answer still arrives.
    @Test("a reload with a new answer still changes what changed")
    func changedReloadStillArrives() async throws {
        let store = try await makeStore(prediction: true)
        await store.load()
        installHandler(until: 12, prediction: true)
        let changed = await changedProperties(during: { await store.load() }, of: store)
        #expect(changed.contains("verdict"))
        #expect(changed.contains("calendar"))
        #expect(store.verdict?.verdict.daysUntilNext == 12)
        #expect(!changed.contains("cycles"), "the cycles list was the same and still changed")
    }

    // MARK: - Measuring

    /// The names of the surface properties that reported a change while
    /// `action` ran. Each property is tracked on its own, so the count says
    /// how many of them changed, not only whether one did.
    private func changedProperties(during action: () async -> Void, of store: CycleStore) async -> [String] {
        let fired = FiredNames()
        for property in Self.surfaceProperties {
            let name = property.name
            withObservationTracking {
                property.read(store)
            } onChange: {
                fired.add(name)
            }
        }
        await action()
        return fired.sorted
    }

    private final class FiredNames: @unchecked Sendable {
        private let lock = NSLock()
        private var names: Set<String> = []

        func add(_ name: String) {
            lock.lock()
            names.insert(name)
            lock.unlock()
        }

        var sorted: [String] {
            lock.lock()
            defer { lock.unlock() }
            return names.sorted()
        }
    }

    // MARK: - Fixture

    private func makeStore(prediction: Bool) async throws -> CycleStore {
        let gate = await makeGate()
        let repo = try CycleRepository(api: makeClient(), outbox: OutboxQueue(inMemory: true))
        installHandler(until: 20, prediction: prediction)
        return CycleStore(repository: repo, gate: gate)
    }

    private func makeClient() -> APIClient {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "0.14.8",
            buildNumber: "1"
        )
        return APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
    }

    private func makeGate() async -> CycleGate {
        let defaults = UserDefaults(suiteName: "CycleStoreQuietReloadTests.\(UUID().uuidString)")!
        let settings = SettingsStore(repo: SettingsRepository(api: makeClient()), defaults: defaults)
        let profileJSON = """
        {"data":{"username":"u","displayName":"U","email":"u@example.com",\
        "avatarUrl":null,"dateOfBirth":null,"gender":"female","heightCm":170,\
        "locale":"de","timezone":"Europe/Berlin","moodReminderEnabled":false},"error":null}
        """
        MockURLProtocol.install { req in
            let path = req.url?.path ?? ""
            let body: String? = switch path {
            case "/api/user/profile": profileJSON
            case "/api/auth/me": #"{"data":{"id":"u1","username":"u","email":"u@example.com","avatarUrl":null},"error":null}"#
            case "/api/integrations/healthkit": #"{"data":{"entries":[],"lastSyncedAt":null},"error":null}"#
            default: nil
            }
            guard let body else {
                return (HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, nil)
            }
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        await settings.load()
        let gate = CycleGate(settings: settings)
        gate.refresh()
        #expect(gate.isCycleTrackingAvailable)
        return gate
    }

    private func installHandler(until: Int, prediction: Bool) {
        let verdict = """
        {"state":"IN_CYCLE","dayOfCycle":9,"cycleLength":28,"phase":"FOLLICULAR",\
        "spans":[{"phase":"MENSTRUAL","fraction":0.18},{"phase":"FOLLICULAR","fraction":0.29},\
        {"phase":"OVULATORY","fraction":0.07},{"phase":"LUTEAL","fraction":0.46}],\
        "cycleStartDate":"2026-06-01","overdueDays":null,"daysUntilNext":\(until),\
        "fertileWindow":{"start":"2026-06-09","end":"2026-06-15","active":true}}
        """
        let predictionJSON = prediction
            ? """
            {"nextPeriodStart":"2026-06-29","nextPeriodEnd":"2026-07-03","predictedOvulation":"2026-06-15",\
            "fertileWindowStart":"2026-06-10","fertileWindowEnd":"2026-06-15","confidence":0.6,\
            "cyclesObserved":4,"stillLearning":false}
            """
            : "null"
        let calendarJSON = """
        {"data":{"profile":{"goal":"GENERAL_HEALTH","rawChartMode":false,\
        "predictionEnabled":true,"cyclesObserved":4},"prediction":\(predictionJSON),\
        "verdict":\(verdict),"days":[{"date":"2026-06-01","isPeriodLogged":true},\
        {"date":"2026-06-02","isPeriodLogged":true}],"stillLearning":false,\
        "meta":{"generatedAt":"2026-06-09T12:20:00Z"}},"error":null}
        """
        let cyclesJSON = """
        {"data":{"cycles":[{"id":"c2","startDate":"2026-06-01","isPredicted":false},\
        {"id":"c1","startDate":"2026-05-04","endDate":"2026-05-31","lengthDays":28,"isPredicted":false}],\
        "stats":null},"error":null}
        """
        let profileJSON = """
        {"data":{"goal":"GENERAL_HEALTH","cycleTrackingEnabled":true,"rawChartMode":false,\
        "predictionEnabled":true,"discreetNotifications":false,"sensitiveCategoryEncryption":false,\
        "typicalCycleLength":null,"typicalPeriodLength":null,"lutealPhaseLength":null,\
        "secondarySymptom":"MUCUS","updatedAt":"2026-06-10T00:00:00.000Z"},"error":null}
        """
        MockURLProtocol.install { req in
            let path = req.url?.path ?? ""
            let body: String = switch path {
            case "/api/cycle/calendar": calendarJSON
            case "/api/cycle/cycles": cyclesJSON
            case "/api/cycle/profile": profileJSON
            default: #"{"data":null,"error":null}"#
            }
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
    }
}
