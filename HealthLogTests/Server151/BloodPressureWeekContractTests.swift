import Foundation
@testable import HealthLog
import Testing

/// The blood pressure week against the server's contract (#308): the
/// examples of its note, and what the app makes of each refusal.
@Suite("Blood pressure week, contract 1.51")
struct BloodPressureWeekContractTests {
    /// Answers the read with `answer` and refuses writes with `failure`.
    private actor Service: BloodPressureWeekServing {
        private let answer: BloodPressureWeek?
        private let failure: HLError?
        private(set) var reads = 0

        init(answer: BloodPressureWeek?, failure: HLError? = nil) {
            self.answer = answer
            self.failure = failure
        }

        func current() async throws -> BloodPressureWeek? {
            reads += 1
            return answer
        }

        func start(_: BloodPressureWeekStart, idempotencyKey _: IdempotencyKey) async throws -> BloodPressureWeek? {
            if let failure { throw failure }
            return answer
        }

        func end(id _: String) async throws {
            if let failure { throw failure }
        }
    }

    private static let route = "bpweek/measurements-blood-pressure-home-week."

    private static func week(_ name: String) throws -> BloodPressureWeek {
        let envelope: BloodPressureWeekEnvelope = try Contract151.answer(route + name)
        return try #require(envelope.week)
    }

    @Test("the third morning: a cuff in the morning and values typed in the evening count together, a second one is to come")
    func active() throws {
        let week = try Self.week("get-active-one")
        #expect(week.status == .active)
        #expect(week.currentDay == 3)
        #expect(week.days.map(\.dayIndex) == Array(1 ... 7))
        let mixed = week.days[1].morning.readings + week.days[1].evening.readings
        #expect(mixed.map(\.counted) == [true, true, true, true])
        #expect(mixed.allSatisfy { BloodPressureWeekWording.reason($0) == nil })
        #expect(week.summary.minPartReadings == 6)
        #expect(week.nextStep?.slot == .morning)
        let waiting = try #require(week.days[2].morning.readings.first)
        #expect(BloodPressureWeekWording.reason(waiting) == String(localized: "bpWeek.reason.waiting"))
    }

    @Test("a finished week with enough readings carries its means and the cited value")
    func means() throws {
        let week = try Self.week("get-completed-with-means")
        #expect(week.status == .completed)
        #expect(week.currentDay == nil)
        #expect(week.summary.overall.systolic != nil)
        #expect(BloodPressureWeekWording.pair(week.summary.overall, units: .standard) != nil)
        #expect(BloodPressureWeekWording.citedReference(week.summary.reference)?.value.systolic == 135)
    }

    @Test("too few readings: counts without means and no value beside them")
    func few() throws {
        let week = try Self.week("get-completed-without-means")
        #expect(week.status == .completed)
        #expect(week.currentDay == nil)
        #expect(week.summary.overall.systolic == nil)
        #expect(week.summary.overall.count == week.progress.countedReadings)
        #expect(week.summary.pulse == nil)
        #expect(week.summary.reference == nil)
        #expect(BloodPressureWeekWording.pair(week.summary.overall, units: .standard) == nil)
    }

    @Test("a week that begins tomorrow runs on no day yet; no week is null")
    func plannedAndNone() throws {
        let planned: BloodPressureWeekEnvelope = try Contract151.answer("home-week-planned")
        #expect(planned.week?.currentDay == nil)
        let none: BloodPressureWeekEnvelope = try Contract151.answer(Self.route + "get-none")
        #expect(none.week == nil)
    }

    @Test("the start goes out with the server's own fields")
    func start() throws {
        var start = BloodPressureWeekStart()
        start.eveningHour = 20
        #expect(try Contract151.matches(JSONEncoder.hlDefault.encode(start), Self.route + "post"))
        #expect(try Self.week("post").currentDay == 1)
        #expect(try !Self.week("id-cancel.post").isShown)
    }

    private struct Night {
        let now: String
        let first: BloodPressureWeekStart.FirstDay
        let day: String?
    }

    /// The day of the week moves at 04:00, as its windows do.
    @Test("between midnight and four the start sheet names the day the week begins on")
    func startAtNight() throws {
        let berlin = try ProfileDay.calendar(in: #require(TimeZone(identifier: "Europe/Berlin")))
        for night in [
            Night(now: "2027-01-06T00:30:00Z", first: .today, day: "2027-01-05"),
            Night(now: "2027-01-06T00:30:00Z", first: .tomorrow, day: "2027-01-06"),
            Night(now: "2027-01-06T02:59:00Z", first: .today, day: "2027-01-05"),
            Night(now: "2027-01-06T03:00:00Z", first: .today, day: nil),
            Night(now: "2027-01-06T12:00:00Z", first: .tomorrow, day: nil),
            Night(now: "2027-01-05T23:30:00Z", first: .tomorrow, day: "2027-01-06")
        ] {
            let now = try #require(ISO8601DateFormatter().date(from: night.now))
            let expected = night.day.flatMap { CalendarDate.localDay($0) }
                .map { String(localized: "bpWeek.startsOn \(HLDateFormat.weekday($0))") }
            #expect(BloodPressureWeekWording.startAtNight(night.first, now: now, calendar: berlin) == expected, "\(night.now)")
        }
    }

    @Test("a start is read again, because a repeated answer is an old one")
    @MainActor
    func startReads() async throws {
        let service = try Service(answer: Self.week("get-active-one"))
        let model = BloodPressureWeekModel()
        #expect(await model.start(BloodPressureWeekStart(), idempotencyKey: IdempotencyKey(), with: service) == .runs)
        #expect(await service.reads == 1)
    }

    @Test("a judged start asks for a new key, a lost one keeps it")
    @MainActor
    func startKeys() async throws {
        func result(_ failure: HLError, week: BloodPressureWeek? = nil) async -> BloodPressureWeekStartResult {
            await BloodPressureWeekModel().start(
                BloodPressureWeekStart(),
                idempotencyKey: IdempotencyKey(),
                with: Service(answer: week, failure: failure)
            )
        }
        let running = try Contract151.refusal(Self.route + "post-already-active", status: 409)
        #expect(try await result(running, week: Self.week("get-active-one")) == .runs)
        #expect(await result(running) == .refused)
        #expect(try await result(Contract151.refusal(Self.route + "post-invalid", status: 422)) == .refused)
        #expect(await result(.network(.timeout)) == .failed)
    }

    @Test("ending a week that is over or gone reads it again and shows no error", arguments: [
        ("id-cancel.post-not-active", 409), ("id-cancel.post-not-found", 404)
    ])
    @MainActor
    func endOfAnOldWeek(refusal: String, status: Int) async throws {
        let model = BloodPressureWeekModel()
        try await model.load(from: Service(answer: Self.week("get-active-one")))
        let failure = try Contract151.refusal(Self.route + refusal, status: status)
        try await model.end(with: Service(answer: Self.week("get-completed-without-means"), failure: failure))
        #expect(model.week?.status == .completed)
        #expect(!model.endFailed)
    }

    // MARK: - Rights

    @Test("a delegate who may only log neither starts nor ends the week")
    func rights() throws {
        func grant(_ level: String) throws -> AccountAccessEntry {
            let json = #"{"accountId":"a","username":"b","level":"\#(level)","recordKind":"shared","sections":["measurements"],"canWrite":\#(level != "read")}"#
            return try JSONDecoder.hlDefault.decode(AccountAccessEntry.self, from: Data(json.utf8))
        }
        #expect(BloodPressureWeekGate.mayChange(active: nil))
        #expect(try BloodPressureWeekGate.mayLog(active: grant("write")))
        #expect(try !BloodPressureWeekGate.mayChange(active: grant("write")))
        #expect(try BloodPressureWeekGate.mayChange(active: grant("manage")))
        #expect(try !BloodPressureWeekGate.mayLog(active: grant("read")))
    }

    // MARK: - Offer and reminder

    @Test("the digest names the offer with the week's key alone, a layout save never")
    func offerHeader() throws {
        let key = ServerFeatureKeys.joined(["measurements.bp-home-week"])
        let named = try #require(DailyDigestRepository.digestHeaders(featureKeys: key)[HeroItemKind.declaredHeader])
        #expect(named.hasSuffix(",bp_week_offer"))
        #expect(!named.contains("sleep_rating"))
        #expect(!HeroItemKind.declaredHeaderValue(featureKeys: key).contains("bp_week_offer"))
        #expect(DailyDigestRepository.digestHeaders(featureKeys: ServerFeatureKeys.joined(["daily.asks"])).isEmpty)
    }

    @Test("the offer opens the start sheet, its No is the server's")
    func offer() throws {
        let ask: DailyAsk = try Contract151.answer("daily-ask-bp-week-offer")
        #expect(ask.kindToken == .bloodPressureWeekOffer)
        let actions = try #require(ask.actions.count == 2 ? ask.actions : nil)
        #expect(TodayAskRoute.resolve(actions[0], of: ask) == .startBloodPressureWeek)
        #expect(TodayAskRoute.resolve(actions[1], of: ask) == .later(dismissKey: "bp_week_offer:cm0example0000000000000099"))
    }

    @Test("a reminder through the relay names its week and carries no reminder to tick off")
    func reminder() {
        let payload = APNsPayload.parse(userInfo: [
            "eventType": "MEASUREMENT_REMINDER",
            "bpHomeWeekId": "cm0example0000000000000001",
            "bpHomeWeekSlot": "morning"
        ])
        #expect(payload?.bpHomeWeekId == "cm0example0000000000000001")
        #expect(payload?.reminderId == nil)
    }

    // MARK: - Two readings at one time

    @Test("the second reading entered for the same minute follows the first by a second")
    func sameMinute() {
        let first = Date(timeIntervalSince1970: 1_800_000_000)
        let later = first.addingTimeInterval(3600)
        #expect(BloodPressureWeekFollowUp.recordedAt(chosen: first, prefilled: later, first: first, now: later) == first
            .addingTimeInterval(1))
        let other = first.addingTimeInterval(60)
        #expect(BloodPressureWeekFollowUp.recordedAt(chosen: other, prefilled: later, first: first, now: later) == other)
        #expect(BloodPressureWeekFollowUp.recordedAt(chosen: later, prefilled: later, first: first, now: later) == later)
    }

    @Test("a time that is taken is said in a sentence of the app")
    func timeTaken() {
        let taken = HLError.server(status: 409, code: "measurement.duplicate_timestamp", message: "raw")
        #expect(taken.userFacingDescription == String(localized: "measure.error.timeTaken"))
        #expect(!taken.shouldPersistToOutbox)
    }
}
