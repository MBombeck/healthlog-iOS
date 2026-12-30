import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// The guided home blood pressure week (#308) behind
/// `measurements.bp-home-week`: the wire form of the draft contract, the gate,
/// start and end, the second reading, and the offer on Home.
@Suite("Blood pressure week", .serialized, .mockURLSession)
struct BloodPressureWeekTests {
    /// Answers without a network.
    private actor Service: BloodPressureWeekServing {
        var answer: BloodPressureWeek?
        var failure: HLError?
        var readFailure: HLError?
        private(set) var ended: [String] = []

        init(answer: BloodPressureWeek? = nil, failure: HLError? = nil, readFailure: HLError? = nil) {
            self.answer = answer
            self.failure = failure
            self.readFailure = readFailure
        }

        func current() async throws -> BloodPressureWeek? {
            if let readFailure { throw readFailure }
            return answer
        }

        func start(_: BloodPressureWeekStart, idempotencyKey _: IdempotencyKey) async throws -> BloodPressureWeek? {
            if let failure { throw failure }
            return answer
        }

        func end(id: String) async throws {
            if let failure { throw failure }
            ended.append(id)
            answer = nil
        }
    }

    private static func week(_ state: BloodPressureWeekFixtures.State) throws -> BloodPressureWeek {
        try JSONDecoder.hlDefault.decode(BloodPressureWeek.self, from: Data(BloodPressureWeekFixtures.json(state).utf8))
    }

    private static func week(
        replacing old: String,
        with new: String,
        in state: BloodPressureWeekFixtures.State
    ) throws -> BloodPressureWeek {
        let json = BloodPressureWeekFixtures.json(state)
        try #require(json.contains(old))
        return try JSONDecoder.hlDefault.decode(
            BloodPressureWeek.self,
            from: Data(json.replacingOccurrences(of: old, with: new).utf8)
        )
    }

    private static func makeAPI() -> APIClient {
        let environment = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.9.0",
            buildNumber: "1"
        )
        return APIClient(environment: environment, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
    }

    // MARK: - Wire

    @Test("A running week decodes with seven days, its slots and the second reading")
    func decodesRunning() throws {
        let week = try Self.week(.running)
        #expect(week.status == .active)
        #expect(week.days.count == 7)
        #expect(week.dayIndexToday == 4)
        #expect(week.days[2].morning.state == .missed)
        #expect(week.days[3].morning.state == .one)
        #expect(week.days[0].morning.readings.first?.reason == .dayOne)
        #expect(week.nextStep?.slot == .morning)
        #expect(week.summary.overall.systolic == nil)
        #expect(week.hasReadings)
    }

    @Test("States and reasons of a newer server read as to come and as not counted")
    func tolerant() throws {
        let state = try Self.week(replacing: #""state":"missed""#, with: #""state":"paused""#, in: .running)
        #expect(state.days[2].morning.state == .upcoming)
        let reason = try Self.week(replacing: #""day_one""#, with: #""moon""#, in: .running)
        let reading = try #require(reason.days[0].morning.readings.first)
        #expect(reading.reason == .other)
        #expect(BloodPressureWeekWording.reason(reading) != nil)
        let step = try Self.week(replacing: "second_reading", with: "dance", in: .running)
        #expect(step.nextStep == nil)
        let status = try Self.week(replacing: #""status":"active""#, with: #""status":"later""#, in: .running)
        #expect(!status.isShown)
    }

    @Test("A counted reading carries no reason")
    func countedHasNoReason() throws {
        let reading = try #require(Self.week(.running).days[1].morning.readings.first)
        #expect(reading.counted)
        #expect(BloodPressureWeekWording.reason(reading) == nil)
    }

    @Test("The three routes and the body of the start")
    func routes() async throws {
        let seen = SeenRequests()
        let body = Data(#"{"data":{"week":null},"error":null}"#.utf8)
        MockURLProtocol.install { request in
            seen.record(request)
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
        }
        let repository = BloodPressureWeekRepository(api: Self.makeAPI())
        #expect(try await repository.current() == nil)
        _ = try await repository.start(BloodPressureWeekStart(), idempotencyKey: IdempotencyKey())
        try await repository.end(id: "w1")
        #expect(seen.all() == [
            "GET /api/measurements/blood-pressure/home-week",
            "POST /api/measurements/blood-pressure/home-week",
            "POST /api/measurements/blood-pressure/home-week/w1/cancel"
        ])
        let wire = try JSONSerialization.jsonObject(with: JSONEncoder.hlDefault.encode(BloodPressureWeekStart())) as? [String: Any]
        #expect(wire?["startDay"] as? String == "today")
        #expect(wire?["morningHour"] as? Int == 7)
        #expect(wire?["eveningHour"] as? Int == 19)
        #expect(wire?["reminders"] as? Bool == true)
        #expect(wire?.count == 4)
    }

    // MARK: - Gate

    @Test("Without the key no page shows the week; with it only blood pressure does")
    func gate() {
        let without = ServerFeatureKeys.joined(["daily.asks", "sleep.night-rating"])
        let with = ServerFeatureKeys.joined(["measurements.bp-home-week"])
        #expect(!BloodPressureWeekGate.isOpen(kind: .bloodPressure, featureKeys: nil))
        #expect(!BloodPressureWeekGate.isOpen(kind: .bloodPressure, featureKeys: without))
        #expect(BloodPressureWeekGate.isOpen(kind: .bloodPressure, featureKeys: with))
        #expect(!BloodPressureWeekGate.isOpen(kind: .pulse, featureKeys: with))
        #expect(BloodPressureWeekGate.mayChange(active: nil))
    }

    // MARK: - Model

    @Test("A start shows the week; one that already runs is shown instead of an error")
    @MainActor
    func start() async throws {
        let running = try Self.week(.running)
        let model = BloodPressureWeekModel()
        #expect(model.canStart)
        #expect(await model.start(BloodPressureWeekStart(), idempotencyKey: IdempotencyKey(), with: Service(answer: running)) == .runs)
        #expect(model.week == running)
        #expect(!model.canStart)

        let second = BloodPressureWeekModel()
        let conflict = HLError.server(status: 409, code: "bpHomeWeek.alreadyActive", message: "")
        #expect(await second.start(
            BloodPressureWeekStart(),
            idempotencyKey: IdempotencyKey(),
            with: Service(answer: running, failure: conflict)
        ) == .runs)
        #expect(second.week == running)

        let third = BloodPressureWeekModel()
        #expect(await third.start(
            BloodPressureWeekStart(),
            idempotencyKey: IdempotencyKey(),
            with: Service(answer: running, failure: .offline)
        ) == .failed)
        #expect(third.week == nil)
    }

    @Test("Ending takes the week away; a failure keeps it and says so")
    @MainActor
    func end() async throws {
        let running = try Self.week(.running)
        let service = Service(answer: running)
        let model = BloodPressureWeekModel()
        await model.load(from: service)
        await model.end(with: service)
        #expect(model.week == nil)
        #expect(await service.ended == [running.id])

        let broken = Service(answer: running, failure: .offline)
        await model.load(from: broken)
        await model.end(with: broken)
        #expect(model.week == running)
        #expect(model.endFailed)
    }

    @Test("A finished week leaves room for a new one, an ended one shows nowhere")
    @MainActor
    func finished() async throws {
        let model = BloodPressureWeekModel()
        try await model.load(from: Service(answer: Self.week(.finished)))
        #expect(model.week?.status == .completed)
        #expect(model.canStart)
        let ended = try Self.week(replacing: #""status":"active""#, with: #""status":"cancelled""#, in: .running)
        await model.load(from: Service(answer: ended))
        #expect(model.week == nil)
    }

    // MARK: - Second reading

    @Test("The step stands until its time has passed")
    func step() async throws {
        let week = try Self.week(.running)
        let until = try #require(week.nextStep?.until)
        #expect(week.dueStep(at: until.addingTimeInterval(-1)) != nil)
        #expect(week.dueStep(at: until) == nil)
        #expect(await BloodPressureWeekFollowUp.step(from: Service(answer: week)) == week.nextStep)
        #expect(await BloodPressureWeekFollowUp.step(from: Service()) == nil)
    }

    @Test("The second reading takes the moment of its save unless the time was set by hand")
    func readingTime() {
        let opened = Date(timeIntervalSince1970: 1_800_000_000)
        let saved = opened.addingTimeInterval(70)
        let chosen = opened.addingTimeInterval(-600)
        #expect(BloodPressureWeekFollowUp.recordedAt(chosen: opened, prefilled: opened, now: saved) == saved)
        #expect(BloodPressureWeekFollowUp.recordedAt(chosen: chosen, prefilled: opened, now: saved) == chosen)
    }

    @Test("Trying again files the second reading under the time of the first attempt")
    func fixedTime() {
        let opened = Date(timeIntervalSince1970: 1_800_000_000)
        let first = opened.addingTimeInterval(70)
        var chosen = opened
        var prefilled: Date? = opened
        #expect(BloodPressureWeekFollowUp.fixTime(chosen: &chosen, prefilled: &prefilled, now: first) == first)
        let again = first.addingTimeInterval(25)
        #expect(BloodPressureWeekFollowUp.fixTime(chosen: &chosen, prefilled: &prefilled, now: again) == first)
        // A time set by hand after the failure still wins.
        chosen = opened.addingTimeInterval(-600)
        #expect(BloodPressureWeekFollowUp.fixTime(chosen: &chosen, prefilled: &prefilled, now: again) == opened.addingTimeInterval(-600))
    }

    @Test("Two attempts without a network leave one time in the outbox, so the server keeps one reading")
    @MainActor
    func queuedTwiceUnderOneTime() async throws {
        let api = StubAPIClient()
        await api.setHandler { _ in throw HLError.offline }
        let store = try MeasurementsStore(repo: MeasurementsRepository(api: api, outbox: OutboxQueue(inMemory: true)))
        let opened = Date(timeIntervalSince1970: 1_800_000_000)
        var chosen = opened
        var prefilled: Date? = opened
        for attempt in 1 ... 2 {
            let captured = await store.captureEntry(
                kind: .bloodPressure,
                value: .bloodPressure(systolic: 126, diastolic: 81),
                note: nil,
                recordedAt: BloodPressureWeekFollowUp.fixTime(
                    chosen: &chosen,
                    prefilled: &prefilled,
                    now: opened.addingTimeInterval(Double(attempt) * 60)
                )
            )
            #expect(captured.outcome == .queued)
        }
        #expect(store.recent.count == 2)
        #expect(Set(store.recent.map(\.recordedAt)) == [opened.addingTimeInterval(60)])
    }

    @Test("The sheet asks for a second reading only of a week that has begun and still runs")
    func isRunning() async throws {
        #expect(try await BloodPressureWeekFollowUp.isRunning(Service(answer: Self.week(.running))))
        #expect(try await BloodPressureWeekFollowUp.isRunning(Service(answer: Self.week(.new))))
        #expect(try await !BloodPressureWeekFollowUp.isRunning(Service(answer: Self.week(.finished))))
        let tomorrow: BloodPressureWeekEnvelope = try Contract151.answer("home-week-planned")
        #expect(await !BloodPressureWeekFollowUp.isRunning(Service(answer: tomorrow.week)))
        // In the night after the seventh day the evening still runs.
        let night = try Self.week(replacing: #""dayIndexToday":4"#, with: #""dayIndexToday":null"#, in: .running)
        #expect(night.currentDay == 4)
        #expect(await BloodPressureWeekFollowUp.isRunning(Service(answer: night)))
        #expect(await !BloodPressureWeekFollowUp.isRunning(Service()))
        #expect(try await !BloodPressureWeekFollowUp.isRunning(Service(answer: Self.week(.running), readFailure: .offline)))
    }

    // MARK: - Result

    @Test("The means are the server's, and the value at home never stands without a source the app can open")
    func result() throws {
        let week = try Self.week(.finished)
        #expect(BloodPressureWeekWording.pair(week.summary.overall, units: .standard) == "128/82")
        let cited = try #require(BloodPressureWeekWording.citedReference(week.summary.reference))
        #expect(cited.value.systolic == 135)
        #expect(cited.value.diastolic == 85)
        #expect(cited.topic == .homeBloodPressure)
        #expect(HLSourcesLink.isRenderable(cited.topic))

        let own = #""citationId":"\#(MedicalSourceID.esh2021HomeBloodPressure.rawValue)""#
        // Known to the app, but no source for a value at home.
        for other in [#""citationId":null"#, #""citationId":"some-new-paper""#, #""citationId":"esh-2023-hypertension""#] {
            let changed = try Self.week(replacing: own, with: other, in: .finished)
            #expect(changed.summary.reference != nil)
            #expect(BloodPressureWeekWording.citedReference(changed.summary.reference) == nil)
        }
        let few = try Self.week(.few)
        #expect(BloodPressureWeekWording.pair(few.summary.overall, units: .standard) == nil)
    }

    @Test("Every state has a form of its own or an ink of its own")
    func dots() {
        let symbols = BloodPressureWeek.Slot.State.allCases.map(BloodPressureWeekDot.symbol)
        #expect(Set(symbols).count == 4)
        #expect(BloodPressureWeekDot.symbol(.open) == BloodPressureWeekDot.symbol(.upcoming))
    }

    @Test("Only days with a reading are listed, in the order of their readings")
    func readings() throws {
        let days = try BloodPressureWeekReadingsPage.days(Self.week(.few))
        #expect(days.map(\.dayIndex) == [1, 2])
        let times = BloodPressureWeekReadingsPage.readings(days[1]).map(\.at)
        #expect(times == times.sorted())
        #expect(times.count == 4)
    }

    @Test("The source of the week is listed among the medical sources only with the server that has it")
    func sourceInHub() {
        func lists(_ featureKeys: String?) -> Bool {
            MedicalSourcesScreen.references(in: .guidelines, featureKeys: featureKeys).contains { $0.id == .esh2021HomeBloodPressure }
        }
        #expect(!lists(nil))
        #expect(!lists(ServerFeatureKeys.joined(["daily.asks"])))
        #expect(lists(ServerFeatureKeys.joined(["measurements.bp-home-week"])))
        #expect(MedicalSourcesScreen.references(in: .guidelines, featureKeys: nil).contains { $0.id == .esh2023Hypertension })
    }

    // MARK: - Home

    @Test("The offer's Yes opens the start sheet, its No stays the server's and never swipes")
    @MainActor
    func offer() {
        let yes = DailyPriorityItem.Action(labelKey: "x", intent: "anything.new", href: nil)
        let later = DailyPriorityItem.Action(labelKey: "y", intent: "ask.later:bp_week_offer:m1", href: nil)
        let ask = DailyAsk(
            kind: "bp_week_offer", tier: "decision", itemKey: "bp_week_offer:m1",
            title: "Blutdruck-Woche", body: nil, actions: [yes, later]
        )
        #expect(TodayAskRoute.resolve(yes, of: ask) == .startBloodPressureWeek)
        #expect(TodayAskRoute.resolve(later, of: ask) == .later(dismissKey: "bp_week_offer:m1"))
        #expect(TodayAskRoute.laterAction(of: ask) == nil)
        #expect(!TodayAskRoute.startBloodPressureWeek.takesRowAway)
        #expect(TodayAsksPresentation.label(yes, of: ask) != TodayAsksPresentation.label(later, of: ask))
        let unknownNo = DailyPriorityItem.Action(labelKey: "z", intent: "bp_week.no", href: nil)
        #expect(TodayAskRoute.resolve(unknownNo, of: ask) == .none)
    }
}

private final class SeenRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func record(_ request: URLRequest) {
        lock.withLock { lines.append("\(request.httpMethod ?? "") \(request.url?.path ?? "")") }
    }

    func all() -> [String] {
        lock.withLock { lines }
    }
}
