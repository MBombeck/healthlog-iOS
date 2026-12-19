import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// **Stimmungscheck, one thing per page (Alex, 13 Dec 2026).**
///
/// A start page in front of every check-in carries the notes and the stem
/// that used to stand over every question; a question page holds the counter,
/// a thin line, the question and its answers; the result adds the change
/// since the last check-in and the score trend with the new point. The
/// crisis card stays bound to item 9 alone and leads the result.
@MainActor
@Suite("Mental-health check-in flow", .serialized, .mockURLSession)
struct MentalHealthCheckInFlowTests {
    private static let form = "HealthLog/Screens/MentalHealth/MentalWellbeingForm.swift"
    private static let intro = "HealthLog/Screens/MentalHealth/MentalWellbeingIntro.swift"
    private static let screen = "HealthLog/Screens/MentalHealth/MentalWellbeingScreen.swift"
    private static let result = "HealthLog/Screens/MentalHealth/MentalWellbeingResult.swift"

    private func makeStore(swr: SWRCoordinator? = nil) -> MentalHealthStore {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.8.0",
            buildNumber: "1"
        )
        let kc = InMemoryKeychain()
        try? kc.setString("token", forKey: KeychainKey.authToken)
        let api = APIClient(environment: env, keychain: kc, sessionConfiguration: .mock())
        let repo = MentalHealthRepository(api: api, outbox: (try? OutboxQueue(inMemory: true))!, swr: swr)
        return MentalHealthStore(repository: repo, presentedLocale: "de-DE")
    }

    private static func row(
        _ id: String,
        _ instrument: MentalHealthInstrument = .phq9,
        score: Int,
        band: String = "mild",
        takenAt: String
    ) -> MentalHealthAssessmentDTO {
        MentalHealthAssessmentDTO(
            id: id, instrument: instrument, locale: "de", version: "1", totalScore: score,
            severityBand: band, item9Flagged: false, crisisShownAt: nil, takenAt: takenAt, createdAt: takenAt
        )
    }

    private static func result(
        id: String? = "new",
        score: Int = 7,
        takenAt: String? = "2026-12-13T00:00:00.000Z",
        serverDerived: Bool = true,
        crisis: CrisisResourceSet? = nil
    ) -> MentalHealthStore.Result {
        MentalHealthStore.Result(
            instrument: .phq9, totalScore: score, severityBand: "mild", actionThreshold: 10,
            item9Flagged: crisis != nil, crisis: crisis, serverDerived: serverDerived,
            wording: .validated, assessmentID: id, takenAt: takenAt
        )
    }

    private static let trendJSON = #"""
    {"instrument":"PHQ9","n":3,"threshold":5,"higherIsBetter":false,
     "first":{"score":12,"takenAt":"2026-10-01T00:00:00.000Z"},
     "previous":{"score":11,"takenAt":"2026-11-15T00:00:00.000Z"},
     "latest":{"score":7,"takenAt":"2026-12-13T00:00:00.000Z"},
     "changeFromPrevious":-4,"changeFromFirst":-5,
     "sincePrevious":"within_threshold","sinceFirst":"improved"}
    """#

    private static func trend() throws -> MentalHealthTrendDTO {
        try JSONDecoder.hlDefault.decode(MentalHealthTrendDTO.self, from: Data(trendJSON.utf8))
    }

    // MARK: - Start page before question 1

    @Test("every check-in opens on the start page, for every instrument and every run")
    func introAlwaysFirst() {
        let store = makeStore()
        for instrument in MentalHealthInstrument.allCases {
            store.begin(instrument)
            #expect(store.phase == .form)
            #expect(store.isOnIntro, "\(instrument) skipped the start page")
            store.startQuestions()
            #expect(!store.isOnIntro)
            store.backToChoose()
            #expect(!store.isOnIntro)
        }
        // A second run of the same instrument shows it again: no remembered state.
        store.begin(.phq9)
        #expect(store.isOnIntro)
    }

    @Test("the screen renders the questions only once the start page is left")
    func screenGatesFormOnIntro() throws {
        let source = try Phase8SourceScan.stripped(Self.screen)
        let gate = try #require(source.range(of: "if store.isOnIntro {"))
        let intro = try #require(source.range(of: "MentalWellbeingIntro(store: store)"))
        let form = try #require(source.range(of: "MentalWellbeingForm(store: store)"))
        #expect(gate.lowerBound < intro.lowerBound)
        #expect(intro.lowerBound < form.lowerBound)
    }

    @Test("the start page carries period, original-wording note, screening note and privacy note, then Weiter")
    func introNotes() throws {
        let phq = MentalWellbeingIntro.noteKeys(instrument: .phq9, translationIsUnvalidated: false)
        #expect(phq == ["mentalHealth.wording.originalNote", "mentalHealth.disclaimer", "mentalHealth.optInNote"])
        let sci = MentalWellbeingIntro.noteKeys(instrument: .sci, translationIsUnvalidated: true)
        #expect(sci == [
            "mentalHealth.instrumentDescription.sci", "mentalHealth.wording.unvalidatedNote",
            "mentalHealth.disclaimer", "mentalHealth.optInNote"
        ])
        // The purpose line is looked up as a whole key, not as a format.
        #expect(MentalWellbeingIntro.purposeKey(.phq9) == "mentalHealth.instrumentSub.phq9")
        let purpose = String(localized: String.LocalizationValue(MentalWellbeingIntro.purposeKey(.phq9)))
        #expect(purpose != MentalWellbeingIntro.purposeKey(.phq9), "the purpose line shows its raw key")
        // The screening note keeps the identifier the review path waits for.
        #expect(MentalWellbeingIntro.identifier(forNoteKey: "mentalHealth.disclaimer") == "mentalHealth.form.disclaimer")

        let source = try Phase8SourceScan.stripped(Self.intro)
        let stem = try #require(source.range(of: "mentalHealth.intro.stem"))
        let next = try #require(source.range(of: "\"mentalHealth.next\""))
        #expect(stem.lowerBound < next.lowerBound, "the stem stands directly before Weiter")
        #expect(source.contains("MentalWellbeingWordingToggle(store: store)"))
    }

    // MARK: - Question page

    @Test("a question page carries no stem sentence and none of the notes")
    func questionPageIsBare() throws {
        #expect(MentalWellbeingForm.stemPlacement(.phq9) == .introOnly)
        #expect(MentalWellbeingForm.stemPlacement(.gad7) == .introOnly)
        // The two whose items finish the stem's sentence keep it compact.
        #expect(MentalWellbeingForm.stemPlacement(.who5) == .progressHint)
        #expect(MentalWellbeingForm.stemPlacement(.sci) == .aboveQuestion)

        let source = try Phase8SourceScan.stripped(Self.form)
        for gone in [
            "mentalHealth.disclaimer", "mentalHealth.instrumentDescription",
            "mentalHealth.wording.originalNote", "mentalHealth.wording.unvalidatedNote", "instrumentHeader"
        ] {
            #expect(!source.contains(gone), "\(gone) stands over the question again")
        }
        let question = try #require(Phase8SourceScan.member(named: "private func questionStep", in: source))
        let stemGate = try #require(question.range(of: "Self.stemPlacement(instrument) == .aboveQuestion"))
        let stem = try #require(question.range(of: "wording?.stem("))
        #expect(stemGate.lowerBound < stem.lowerBound, "the stem above a question is the SCI's only")
    }

    @Test("the counter says 'Frage x von y' over the scored questions, the line fills with them")
    func progress() throws {
        let third = try #require(MentalWellbeingForm.progress(step: 2, scoredCount: 9))
        #expect(third.current == 3 && third.total == 9)
        let text = String(localized: "mentalHealth.progress.question \(third.current) \(third.total)")
        #expect(text.contains("3") && text.contains("9"))
        #expect(text != "mentalHealth.progress.question 3 9", "the counter key is missing from the catalogue")

        #expect(MentalWellbeingForm.progressFraction(step: 0, totalSteps: 10) == 0.1)
        #expect(MentalWellbeingForm.progressFraction(step: 9, totalSteps: 10) == 1)
        #expect(MentalWellbeingForm.progressFraction(step: 0, totalSteps: 0) == 0)
    }

    @Test("back from question 1 returns to the start page with the answers kept; the cross asks once answers would go")
    func backAndAbort() throws {
        let store = makeStore()
        store.begin(.gad7)
        store.startQuestions()
        store.setAnswer(2, at: 0)
        store.returnToIntro()
        #expect(store.isOnIntro)
        #expect(store.answers.first == 2, "back to the start page lost an answer")
        #expect(store.hasAnswers, "the cross would leave without asking")
        store.backToChoose()
        #expect(store.answers.isEmpty)
        #expect(store.phase == .choose)

        let form = try Phase8SourceScan.stripped(Self.form)
        let back = try #require(Phase8SourceScan.member(named: "private func goBack", in: form))
        #expect(back.contains("store.returnToIntro()"))
        let screen = try Phase8SourceScan.stripped(Self.screen)
        #expect(screen.contains("showAbortConfirm = true"))
        #expect(screen.contains("\"mentalHealth.abort\""))
    }

    // MARK: - Result: trend line and chart

    @Test("the history read decodes the server's trends beside the rows")
    func decodesTrends() throws {
        let json = Data(#"{"assessments":[],"trends":[\#(Self.trendJSON),{"instrument":"AUDITC","threshold":1}]}"#.utf8)
        let response = try JSONDecoder.hlDefault.decode(MentalHealthHistoryResponse.self, from: json)
        #expect(response.trends.count == 1, "an unknown instrument's trend drops out alone")
        let trend = try #require(response.trends.first)
        #expect(trend.instrument == .phq9)
        #expect(trend.changeFromPrevious == -4)
        #expect(trend.sincePrevious == .withinThreshold)
        #expect(trend.sinceFirst == .improved)
    }

    @Test("the store's history load carries the trends, in one request")
    func storeLoadsTrends() async {
        nonisolated(unsafe) var calls = 0
        let body = Data(#"{"data":{"assessments":[],"trends":[\#(Self.trendJSON)]},"error":null}"#.utf8)
        MockURLProtocol.install { req in
            if req.targets("/api/mental-health/assessments") { calls += 1 }
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
        }
        let store = makeStore()
        await store.load()
        #expect(calls == 1)
        #expect(store.trends.first?.threshold == 5)
    }

    @Test("the change line counts only a trend that ends on this result, worded as on the web")
    func trendLine() throws {
        let trend = try Self.trend()
        let store = makeStore()
        store.seedForTesting(history: [], trends: [trend])

        #expect(MentalHealthStore.trend(for: Self.result(), in: [trend]) == trend)
        // A trend from before the submit, and the provisional offline result, say nothing.
        #expect(MentalHealthStore.trend(for: Self.result(takenAt: "2026-12-01T00:00:00.000Z"), in: [trend]) == nil)
        #expect(MentalHealthStore.trend(for: Self.result(serverDerived: false), in: [trend]) == nil)

        let lines = MentalHealthTrendWording.lines(for: trend)
        #expect(lines.map(\.since) == [.previous, .first], "from the third check-in on both lines stand")
        #expect(lines.first?.change == -4)
        #expect(lines.first?.verdict == .withinThreshold)
        let text = try MentalHealthTrendWording.text(#require(lines.first))
        #expect(text.contains("\u{2212}4"))
        #expect(text.contains("5"))
        #expect(!text.contains("mentalHealth.trend"), "a trend key is missing from the catalogue")
        #expect(MentalHealthTrendWording.sign(3) == "+")
        #expect(MentalHealthTrendWording.sign(0).isEmpty)
    }

    @Test("a first check-in and a second one give no and one change line")
    func trendLineCounts() {
        let first = MentalHealthTrendDTO(
            instrument: .gad7, n: 1, threshold: 4,
            first: .init(score: 6, takenAt: "2026-12-13T00:00:00.000Z"), previous: nil,
            latest: .init(score: 6, takenAt: "2026-12-13T00:00:00.000Z"),
            changeFromPrevious: nil, changeFromFirst: nil, sincePrevious: nil, sinceFirst: nil
        )
        #expect(MentalHealthTrendWording.lines(for: first).isEmpty)
        let second = MentalHealthTrendDTO(
            instrument: .gad7, n: 2, threshold: 4,
            first: .init(score: 6, takenAt: "2026-11-13T00:00:00.000Z"),
            previous: .init(score: 6, takenAt: "2026-11-13T00:00:00.000Z"),
            latest: .init(score: 11, takenAt: "2026-12-13T00:00:00.000Z"),
            changeFromPrevious: 5, changeFromFirst: 5, sincePrevious: .worsened, sinceFirst: .worsened
        )
        #expect(MentalHealthTrendWording.lines(for: second).map(\.since) == [.previous])
    }

    @Test("the chart ends on the new result, also offline and on a same-day tie")
    func resultPoints() {
        let history = [
            Self.row("old", score: 11, takenAt: "2026-11-15T00:00:00.000Z"),
            Self.row("who", .who5, score: 60, takenAt: "2026-12-01T00:00:00.000Z"),
            Self.row("sameDay", score: 9, takenAt: "2026-12-13T00:00:00.000Z"),
            Self.row("new", score: 7, takenAt: "2026-12-13T00:00:00.000Z")
        ]
        let points = MentalHealthStore.resultPoints(for: Self.result(), history: history)
        #expect(points.map(\.id) == ["old", "sameDay", "new"], "another instrument or order slipped in")
        #expect(points.last?.score == 7)

        // Offline: the provisional result is not in the history yet.
        let offline = MentalHealthStore.resultPoints(
            for: Self.result(id: nil, takenAt: nil, serverDerived: false),
            history: Array(history.prefix(1))
        )
        #expect(offline.map(\.score) == [11, 7])
    }

    @Test("the result stacks crisis card, result, chart, Verlauf and licence line, the chart from two points")
    func resultBlocks() {
        #expect(MentalWellbeingResult.blocks(for: Self.result(), chartPoints: 3, hasHistory: true)
            == [.result, .chart, .history, .attribution])
        #expect(MentalWellbeingResult.blocks(for: Self.result(), chartPoints: 1, hasHistory: false)
            == [.result, .attribution])
    }

    // MARK: - Crisis card

    @Test("item 9 above zero puts the unchanged crisis card above the result")
    func crisisCardLeads() throws {
        let store = makeStore()
        var items = Array(repeating: 0, count: 9)
        items[8] = 1
        store.applyOfflineResultForTesting(instrument: .phq9, items: items)
        let result = try #require(store.result)
        let crisis = try #require(result.crisis, "a positive item 9 went unsignposted")
        #expect(crisis == CrisisResourceFallback.forLocale("de-DE"))
        #expect(MentalWellbeingResult.blocks(for: result, chartPoints: 2, hasHistory: true).first == .crisis)

        // Item 9 at zero: no card, however high the total.
        store.applyOfflineResultForTesting(instrument: .phq9, items: [3, 3, 3, 3, 3, 3, 3, 3, 0])
        let calm = try #require(store.result)
        #expect(calm.crisis == nil)
        #expect(!MentalWellbeingResult.blocks(for: calm, chartPoints: 2, hasHistory: true).contains(.crisis))

        // The card itself is the same view with the same identifier.
        let source = try Phase8SourceScan.stripped(Self.result)
        #expect(source.contains("MentalHealthCrisisCard(crisis: crisis)"))
        #expect(source.contains("\"mentalHealth.crisisCard\""))
    }

    // MARK: - Cards on the overview

    @Test("the card shows 'Fällig' only with an enabled reminder for that questionnaire, the earliest one")
    func dueOnlyWithReminder() throws {
        let decoder = JSONDecoder.hlDefault
        func reminder(_ id: String, _ type: String?, due: String, enabled: Bool = true) throws -> MeasurementReminderRow {
            let typeJSON = type.map { "\"\($0)\"" } ?? "null"
            return try decoder.decode(MeasurementReminderRow.self, from: Data("""
            {"id":"\(id)","label":"","measurementType":\(typeJSON),"intervalDays":28,"origin":"VORSORGE",
             "nextDueAt":"\(due)","enabled":\(enabled)}
            """.utf8))
        }
        let reminders = try [
            reminder("a", "PHQ9_SCORE", due: "2026-12-20T00:00:00.000Z"),
            reminder("b", "PHQ9_SCORE", due: "2026-12-15T00:00:00.000Z"),
            reminder("c", "GAD7_SCORE", due: "2026-12-14T00:00:00.000Z", enabled: false),
            reminder("d", nil, due: "2026-12-14T00:00:00.000Z")
        ]
        let earliest = try #require(MentalHealthStartFacts.nextDueDate(for: .phq9, in: reminders))
        #expect(earliest == MentalHealthDateFormat.date("2026-12-15T00:00:00.000Z"))
        #expect(MentalHealthStartFacts.nextDueDate(for: .gad7, in: reminders) == nil, "a paused reminder is no due date")
        #expect(MentalHealthStartFacts.nextDueDate(for: .who5, in: reminders) == nil)

        let now = try #require(MentalHealthDateFormat.date("2026-12-13T10:00:00Z"))
        let with = MentalHealthStartFacts(
            instrument: .phq9,
            last: Self.row("x", score: 7, takenAt: "2026-11-15T00:00:00.000Z"),
            reminders: reminders,
            now: now
        )
        #expect(with.nextDue == VorsorgeCard.dueDisplayText(nextDueAt: earliest, now: now))
        #expect(with.lastTaken != nil)
        #expect(with.hasHistory)
        let without = MentalHealthStartFacts(instrument: .sci, last: nil, reminders: reminders, now: now)
        #expect(without.nextDue == nil)
        #expect(without.lastTaken == nil)
        #expect(!without.hasHistory)
    }

    // MARK: - Update path

    @Test("a cache row from before the trends (a bare row array) still paints the history")
    func legacyCacheRow() async throws {
        let legacy = try JSONEncoder.hlDefault.encode([Self.row("cached", score: 8, takenAt: "2026-11-15T00:00:00.000Z")])
        let snapshot = try JSONDecoder.hlDefault.decode(MentalHealthHistorySnapshot.self, from: legacy)
        #expect(snapshot.assessments.map(\.id) == ["cached"])
        #expect(snapshot.trends.isEmpty)

        // The same row through the cache, offline, as the first start after the update reads it.
        let cache = try SWRCache(modelContainer: SWRCache.makeInMemory())
        try await cache.write(.mentalHealthHistory, payload: legacy, at: .now.addingTimeInterval(-3600))
        let swr = SWRCoordinator(cache: cache, reachability: Offline())
        nonisolated(unsafe) var calls = 0
        MockURLProtocol.install { req in
            calls += 1
            return (HTTPURLResponse(url: req.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data())
        }
        let store = makeStore(swr: swr)
        await store.load()
        #expect(store.history.map(\.id) == ["cached"])
        #expect(store.trends.isEmpty)
        #expect(store.lastError == nil)
        #expect(calls == 0)
        #expect(store.resultTrend == nil)
    }

    private struct Offline: ReachabilityProviding, @unchecked Sendable {
        var isOnlineStream: AsyncStream<Bool> {
            get async {
                AsyncStream { c in
                    c.yield(false)
                    c.finish()
                }
            }
        }

        func isCurrentlyOnline() async -> Bool {
            false
        }
    }
}
