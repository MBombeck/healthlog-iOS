import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// **H4 (Bughunt 3) — no on-device forecast where the server withholds one.**
///
/// `GET /api/cycle/calendar` answers `prediction: null` exactly when
/// `forecastActive` is false (`src/lib/cycle/engine-adapter.ts`): prediction
/// switched off, raw-chart mode, or a pregnancy / postpartum state with
/// `pregnancy.predictionsPaused`. The app used to read every `null` as "still
/// learning" and paint its own "next period" card. Same harness as
/// `CyclePredictionProvenanceTests`: real `APIClient`, `MockURLProtocol`.
@MainActor
@Suite("H4 — the withheld cycle forecast stays withheld", .serialized, .mockURLSession)
struct CycleForecastWithheldH4Tests {
    private func makeClient() -> APIClient {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "0.14.8",
            buildNumber: "1"
        )
        return APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
    }

    private func makeSettings() -> SettingsStore {
        let repo = SettingsRepository(api: makeClient())
        let defaults = UserDefaults(suiteName: "CycleForecastWithheldH4Tests.\(UUID().uuidString)")!
        return SettingsStore(repo: repo, defaults: defaults)
    }

    private func makeFemaleSettings() async -> SettingsStore {
        let settings = makeSettings()
        let profileJSON = """
        {"data":{"username":"u","displayName":"U","email":"u@example.com",\
        "avatarUrl":null,"dateOfBirth":null,"gender":"female","heightCm":170,\
        "locale":"de","timezone":"Europe/Berlin","moodReminderEnabled":false},"error":null}
        """
        let meJSON = #"{"data":{"id":"u1","username":"u","email":"u@example.com","avatarUrl":null},"error":null}"#
        let hkJSON = #"{"data":{"entries":[],"lastSyncedAt":null},"error":null}"#
        MockURLProtocol.install { req in
            let path = req.url?.path ?? ""
            let body: String
            switch path {
            case "/api/user/profile": body = profileJSON
            case "/api/auth/me": body = meJSON
            case "/api/integrations/healthkit": body = hkJSON
            default:
                return (HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, nil)
            }
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        await settings.load()
        return settings
    }

    /// An open-gate store whose calendar route answers with `predictionJSON`
    /// and whose cycles route answers with `cyclesJSON`.
    private func makeStore(
        calendarProfile: String,
        pregnancy: String = "",
        profileFlags: String = #""rawChartMode":false,"predictionEnabled":true"#
    ) async throws -> CycleStore {
        let predictionJSON = "null"
        let cyclesJSON = cyclesJSON
        let settings = await makeFemaleSettings()
        let gate = CycleGate(settings: settings)
        gate.refresh()
        #expect(gate.isCycleTrackingAvailable)
        let repo = try CycleRepository(api: makeClient(), outbox: OutboxQueue(inMemory: true))
        let store = CycleStore(repository: repo, gate: gate)
        let calendarJSON = """
        {"data":{"profile":{"goal":"GENERAL_HEALTH",\(calendarProfile),"cyclesObserved":4},\(pregnancy)\
        "prediction":\(predictionJSON),\
        "days":[],"from":"2026-01-01","to":"2026-12-31"},"error":null}
        """
        let profileJSON = """
        {"data":{"goal":"GENERAL_HEALTH","cycleTrackingEnabled":true,\(profileFlags),\
        "discreetNotifications":false,"sensitiveCategoryEncryption":false,\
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
        return store
    }

    /// Four cycles at 28-day spacing, ending recently enough that the engine has
    /// a real (non-priors) history whatever "today" is when the suite runs.
    private var cyclesJSON: String {
        let today = CycleCalendarWindow.todayKey()
        let starts = [84, 56, 28, 0].map { CyclePredictionEngine.addDays(today, -$0) }
        let rows = starts.map { start in
            """
            {"id":"c-\(start)","startDate":"\(start)","endDate":null,"periodEndDate":null,\
            "lengthDays":null,"ovulationDate":null,"ovulationConfirmed":false,\
            "isPredicted":false,"syncVersion":1,"updatedAt":null}
            """
        }
        return "{\"data\":{\"cycles\":[\(rows.joined(separator: ","))],\"stats\":null},\"error\":null}"
    }

    private static let on = #""rawChartMode":false,"predictionEnabled":true"#

    @Test("prediction switched off: no on-device forecast")
    func predictionOff() async throws {
        let flags = #""rawChartMode":false,"predictionEnabled":false"#
        let store = try await makeStore(calendarProfile: flags, profileFlags: flags)
        await store.load()
        #expect(store.prediction == nil)
        #expect(store.predictionProvenance == nil)
        #expect(store.offlinePrediction == nil)
    }

    @Test("raw-chart mode: no on-device forecast")
    func rawChart() async throws {
        let flags = #""rawChartMode":true,"predictionEnabled":true"#
        let store = try await makeStore(calendarProfile: flags, profileFlags: flags)
        await store.load()
        #expect(store.prediction == nil)
        #expect(store.predictionProvenance == nil)
    }

    @Test("pregnancy pauses the forecast: no on-device forecast")
    func pregnancyPaused() async throws {
        let pregnancy = #""pregnancy":{"storedState":"PREGNANT","state":"PREGNANT","predictionsPaused":true,"lapsed":false},"#
        let store = try await makeStore(calendarProfile: Self.on, pregnancy: pregnancy)
        await store.load()
        #expect(store.prediction == nil)
        #expect(store.predictionProvenance == nil)
        #expect(store.offlinePrediction == nil)
    }

    @Test("forecast on and no server prediction: the on-device fallback still runs")
    func fallbackStillRuns() async throws {
        let pregnancy = #""pregnancy":{"storedState":null,"state":null,"predictionsPaused":false,"lapsed":false},"#
        let store = try await makeStore(calendarProfile: Self.on, pregnancy: pregnancy)
        await store.load()
        #expect(store.predictionProvenance == .onDevice)
        #expect(store.prediction != nil)
    }
}
