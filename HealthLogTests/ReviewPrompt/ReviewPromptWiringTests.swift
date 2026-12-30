import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// Pins who never sees the prompt, and what the shell reads around it.
@Suite("Review prompt environment")
struct ReviewPromptEnvironmentTests {
    @Test("The public demo, UI tests, and unit tests count as demo")
    func demo() {
        let own = URL(string: "https://health.example.org")
        #expect(ReviewPromptEnvironment.isDemo(baseURL: URL(string: "https://demo.healthlog.dev"), arguments: [], environment: [:]))
        #expect(ReviewPromptEnvironment.isDemo(baseURL: own, arguments: ["-uitest-hermetic"], environment: [:]))
        #expect(ReviewPromptEnvironment.isDemo(baseURL: own, arguments: [], environment: ["XCTestConfigurationFilePath": "x"]))
        #expect(!ReviewPromptEnvironment.isDemo(baseURL: own, arguments: ["-AppleLanguages"], environment: [:]))
        #expect(!ReviewPromptEnvironment.isDemo(baseURL: nil, arguments: [], environment: [:]))
    }

    @Test("Tabs with a router path are at their root only with an empty path")
    @MainActor
    func routerRoot() {
        let router = AppRouter()
        #expect(ReviewPromptEnvironment.routerSaysRoot(tab: .home, router: router) == true)
        #expect(ReviewPromptEnvironment.routerSaysRoot(tab: .meds, router: router) == true)
        #expect(ReviewPromptEnvironment.routerSaysRoot(tab: .more, router: router) == true)
        router.homePath.append("detail")
        #expect(ReviewPromptEnvironment.routerSaysRoot(tab: .home, router: router) == false)
        #expect(ReviewPromptEnvironment.routerSaysRoot(tab: .measure, router: router) == false)
        #expect(ReviewPromptEnvironment.routerSaysRoot(tab: .insights, router: router) == nil)
    }

    @Test("A dose is due by count, unknown without today's list, and never with the module off")
    @MainActor
    func dueDose() {
        #expect(ReviewPromptEnvironment.hasDueDose(medicationsEnabled: true, hasListOfToday: true, dueCount: 1) == true)
        #expect(ReviewPromptEnvironment.hasDueDose(medicationsEnabled: true, hasListOfToday: true, dueCount: 0) == false)
        #expect(ReviewPromptEnvironment.hasDueDose(medicationsEnabled: true, hasListOfToday: false, dueCount: 0) == nil)
        #expect(ReviewPromptEnvironment.hasDueDose(medicationsEnabled: false, hasListOfToday: false, dueCount: 0) == false)
    }
}

/// Pins the row under About > Links.
@Suite("Rate HealthLog row")
struct RateRowTests {
    @Test("The row opens the rating form of this app")
    @MainActor
    func target() {
        #expect(SettingsAboutScreen.rateURL?.absoluteString == "https://apps.apple.com/app/id6769501341?action=write-review")
    }

    @Test("The row is named in every language", arguments: ["en", "de", "nl", "es", "ru", "ko", "zh-Hans"])
    func named(_ language: String) throws {
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        let bundle = try #require(Bundle(path: path))
        let title = bundle.localizedString(forKey: "settings.about.rate", value: nil, table: nil)
        #expect(title != "settings.about.rate")
        #expect(title.contains("HealthLog"))
    }
}

/// Pins that the stores report the moments the prompt has to know about.
@MainActor
@Suite("Review prompt hooks", .serialized, .mockURLSession)
struct ReviewPromptHookTests {
    private func makeAPI() -> APIClient {
        let environment = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.8.0",
            buildNumber: "1"
        )
        return APIClient(environment: environment, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
    }

    private nonisolated static func answer(status: Int, _ json: String) {
        MockURLProtocol.install { request in
            (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(json.utf8))
        }
    }

    @Test("Each mood reports once with how its save ended")
    func moodHook() async throws {
        let api = StubAPIClient()
        let outbox = try OutboxQueue(inMemory: true)
        let store = MoodStore(repo: MoodRepository(api: api, outbox: outbox))
        var reported: [(Int, MedicationsStore.WriteOutcome)] = []
        store.onLogged = { reported.append(($0, $1)) }

        await api.setHandler { _ in throw HLError.server(status: 422, code: "BAD_REQUEST", message: "no") }
        _ = await store.logReturningOutcome(score: 4, tags: [], note: nil)
        #expect(reported.count == 1)
        #expect(reported.first?.1.didLand == false)

        await api.setHandler { _ in throw HLError.offline }
        _ = await store.logReturningOutcome(score: 2, tags: [], note: nil)
        #expect(reported.count == 2)
        #expect(reported.last?.0 == 2)
        #expect(reported.last?.1 == .queued)
    }

    @Test("A completed questionnaire reports when it is sent, also when the upload fails; an incomplete one does not")
    func questionnaireHook() async throws {
        Self.answer(status: 500, #"{"data":null,"error":"boom"}"#)
        let outbox = try OutboxQueue(inMemory: true)
        let store = MentalHealthStore(
            repository: MentalHealthRepository(api: makeAPI(), outbox: outbox), presentedLocale: "en"
        )
        var reports = 0
        store.onSubmitted = { reports += 1 }
        store.begin(.gad7)
        await store.submit()
        #expect(reports == 0)
        for index in 0 ..< MentalHealthInstrument.gad7.itemCount {
            store.setAnswer(0, at: index)
        }
        await store.submit()
        #expect(reports == 1)
    }

    @Test("A seizure reports when it is timed and when it is entered, also when the save fails")
    func seizureHook() async {
        Self.answer(status: 500, #"{"data":null,"error":"boom"}"#)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("seizure-\(UUID().uuidString).json")
        let store = SeizuresStore(repository: SeizuresRepository(api: makeAPI()), timerStore: SeizureTimerStore(url: file))
        var reports = 0
        store.onSeizureLogged = { reports += 1 }
        store.startTimer()
        #expect(reports == 1)
        let write = store.timer?.write(stoppedAt: .now)
        #expect(await store.stopTimer() == nil)
        #expect(reports == 2)
        store.discardTimer()
        #expect(reports == 2)
        if let write { _ = await store.create(write, idempotencyKey: IdempotencyKey()) }
        #expect(reports == 3)
    }

    // MARK: Open illness

    private func openIllness(status: Int = 200, lifecycle: String? = nil, resolved: Bool = false) async throws -> Bool? {
        let row = lifecycle.map {
            """
            {"id":"a","label":"x","type":"INFECTION","lifecycle":"\($0)","onsetAt":"2026-12-01T08:00:00.000Z",
             "resolvedAt":\(resolved ? "\"2026-12-09T08:00:00.000Z\"" : "null"),"parentConditionId":null,"note":null,
             "createdAt":"2026-12-01T08:00:00.000Z","updatedAt":"2026-12-01T08:00:00.000Z"}
            """
        }
        let list = #"{"data":[\#(row ?? "")],"error":null}"#
        let refusal = #"{"data":null,"error":"no","meta":{"errorCode":"illness.disabled"}}"#
        Self.answer(status: status, status == 200 ? list : refusal)
        let store = try IllnessStore(repository: IllnessRepository(api: makeAPI(), outbox: OutboxQueue(inMemory: true)))
        let answer = await store.hasOpenNonChronicEpisode()
        #expect(store.episodes.isEmpty && store.lastError == nil && !store.isDisabled, "the page's state is untouched")
        return answer
    }

    @Test("An open illness counts, a chronic or a past one does not")
    func illnessAnswers() async throws {
        #expect(try await openIllness(lifecycle: "ACUTE") == true)
        #expect(try await openIllness(lifecycle: "FLARE") == true)
        #expect(try await openIllness(lifecycle: "CHRONIC_ONGOING") == false)
        #expect(try await openIllness(lifecycle: "ACUTE", resolved: true) == false)
        #expect(try await openIllness() == false)
    }

    @Test("A list that cannot be read is unknown, a switched-off module is a no")
    func illnessUnreadable() async throws {
        #expect(try await openIllness(status: 500) == nil)
        #expect(try await openIllness(status: 403) == false)
    }
}
