import Foundation
@testable import HealthLog
import Testing

/// **A screener starts without the last result (#211, web 1.50).**
///
/// Seeing the previous score right before answering pulls the new answers
/// toward it. So the card on the wellbeing landing says what the
/// questionnaire is, how many questions it has, when it was last filled in
/// and when it is due, and nothing about its score or band; the start page in
/// front of question 1 holds no result either. Past results stand behind
/// "Verlauf", reached on purpose. The result screen after a check-in still
/// shows the new score and band.
@MainActor
@Suite("Screener start without the last result")
struct ScreenerStartWithoutLastResultTests {
    private static let screen = "HealthLog/Screens/MentalHealth/MentalWellbeingScreen.swift"
    private static let result = "HealthLog/Screens/MentalHealth/MentalWellbeingResult.swift"
    private static let intro = "HealthLog/Screens/MentalHealth/MentalWellbeingIntro.swift"
    private static let history = "HealthLog/Screens/MentalHealth/MentalHealthHistoryPage.swift"
    private static let vorsorge = "HealthLog/Screens/Notifications/VorsorgeReminderDetailSheet.swift"

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .gmt
        return calendar
    }()

    private static func assessment(score: Int, band: String, takenAt: String) -> MentalHealthAssessmentDTO {
        MentalHealthAssessmentDTO(
            id: "a1",
            instrument: .phq9,
            locale: "de",
            version: "1",
            totalScore: score,
            severityBand: band,
            item9Flagged: false,
            crisisShownAt: nil,
            takenAt: takenAt,
            createdAt: takenAt
        )
    }

    private static func now() throws -> Date {
        try #require(MentalHealthDateFormat.date("2026-12-01T10:00:00Z"))
    }

    // MARK: - What the card and the start sheet say

    @Test("the start facts carry name, purpose with question count, last and due date, never score or band")
    func startFactsHoldNoScore() throws {
        let last = Self.assessment(score: 23, band: "severe", takenAt: "2026-11-20T08:00:00Z")
        let facts = try MentalHealthStartFacts(instrument: .phq9, last: last, now: Self.now(), calendar: Self.calendar)

        #expect(facts.titleKey == "mentalHealth.instrument.phq9")
        // Purpose and question count in one catalogue line.
        #expect(facts.purposeKey == "mentalHealth.instrumentSub.phq9")
        let taken = try #require(MentalHealthDateFormat.date(last.takenAt))
        #expect(try facts.lastTaken == VorsorgeCard.lastDoneDisplayText(
            lastSatisfiedAt: taken,
            now: Self.now(),
            calendar: Self.calendar
        ))

        let band = MentalWellbeingResult.bandLabel(instrument: .phq9, band: "severe")
        let shown = Mirror(reflecting: facts).children.compactMap { child -> String? in
            if let text = child.value as? String { return text }
            if let text = child.value as? String? { return text }
            return nil
        }
        // Title, purpose and last filled in; no reminder, so no due line.
        #expect(shown.count == 3)
        #expect(facts.nextDue == nil)
        for text in shown {
            #expect(!text.contains("23"), "the score stands in \(text)")
            #expect(!text.contains(band), "the band stands in \(text)")
            #expect(!text.contains("severe"), "the band key stands in \(text)")
        }
    }

    @Test("'last filled in' reads today, yesterday, or the date, like the preventive-care card")
    func lastTakenIsADay() throws {
        let today = try MentalHealthStartFacts(
            instrument: .gad7,
            last: Self.assessment(score: 5, band: "mild", takenAt: "2026-12-01T07:00:00Z"),
            now: Self.now(),
            calendar: Self.calendar
        )
        #expect(today.lastTaken == String(localized: "medications.today"))

        let yesterday = try MentalHealthStartFacts(
            instrument: .gad7,
            last: Self.assessment(score: 5, band: "mild", takenAt: "2026-11-30T07:00:00Z"),
            now: Self.now(),
            calendar: Self.calendar
        )
        #expect(yesterday.lastTaken == String(localized: "medications.yesterday"))
    }

    @Test("before the first check-in there is no 'last filled in' line")
    func neverTaken() throws {
        let facts = try MentalHealthStartFacts(instrument: .who5, last: nil, now: Self.now(), calendar: Self.calendar)
        #expect(facts.lastTaken == nil)
        #expect(facts.titleKey == "mentalHealth.instrument.who5")
    }

    @Test("the landing, its cards and the start page render no score and no band")
    func screenSourceHoldsNoScore() throws {
        let source = try Phase8SourceScan.stripped(Self.screen)
        var beforeStart = try [
            "struct MentalHealthStartFacts",
            "private struct MentalHealthInstrumentCard"
        ].map { try #require(Phase8SourceScan.member(named: $0, in: source), "\($0) is gone") }
        try beforeStart.append(Phase8SourceScan.stripped(Self.intro))
        for (member, token) in beforeStart.flatMap({ member in
            ["totalScore", "severityBand", "bandLabel", "mentalHealth.band.", "mentalHealth.lastScore", "HistoryChart"]
                .map { (member, $0) }
        }) {
            #expect(!member.contains(token), "\(token) stands before the start again")
        }
        #expect(beforeStart[1].contains("mentalHealth.card.lastTaken"))
        #expect(beforeStart[1].contains("mentalHealth.card.fill"))
        #expect(beforeStart[1].contains("vorsorge.card.nextDue"))
    }

    // MARK: - History stays reachable, on purpose

    @Test("'Verlauf' on the card and the card itself push the history page")
    func historyIsReachable() throws {
        let source = try Phase8SourceScan.stripped(Self.screen)
        let screen = try #require(Phase8SourceScan.member(named: "struct MentalWellbeingScreen", in: source))
        let destination = try #require(screen.range(of: "navigationDestination(item: $historyInstrument)"))
        let page = try #require(screen.range(of: "MentalHealthInstrumentHistoryPage(instrument:"))
        #expect(destination.lowerBound < page.lowerBound)
        let card = try #require(Phase8SourceScan.member(named: "private struct MentalHealthInstrumentCard", in: source))
        #expect(card.contains("Button(action: onOpenHistory)"))
        #expect(card.contains("\"mentalHealth.card.history\""))
    }

    @Test("the history page shows each past check-in with its score and band")
    func historyShowsResults() throws {
        let row = Self.assessment(score: 23, band: "severe", takenAt: "2026-11-20T08:00:00Z")
        let content = MentalHealthHistoryRowContent(row: row)
        #expect(content.score == 23)
        #expect(content.band == MentalWellbeingResult.bandLabel(instrument: .phq9, band: "severe"))

        let source = try Phase8SourceScan.stripped(Self.history)
        let page = try #require(Phase8SourceScan.member(named: "struct MentalHealthInstrumentHistoryPage", in: source))
        #expect(page.contains("MentalHealthHistoryChart(instrument:"))
        #expect(page.contains("MentalHealthDetailHistoryRow(row:"))
    }

    @Test("history rows are listed newest first")
    func historyOrder() {
        let older = Self.assessment(score: 4, band: "minimal", takenAt: "2026-10-01T08:00:00Z")
        let newer = MentalHealthAssessmentDTO(
            id: "a2", instrument: .phq9, locale: "de", version: "1", totalScore: 9,
            severityBand: "mild", item9Flagged: false, crisisShownAt: nil,
            takenAt: "2026-11-01T08:00:00Z", createdAt: "2026-11-01T08:00:00Z"
        )
        #expect(MentalHealthInstrumentHistoryPage.newestFirst([older, newer]).map(\.id) == ["a2", "a1"])
    }

    // MARK: - The result screen is unchanged

    @Test("the result after a check-in still shows the new score and its band")
    func resultScreenUnchanged() throws {
        let source = try Phase8SourceScan.stripped(Self.result)
        let block = try #require(Phase8SourceScan.member(named: "private func scoreBlock", in: source))
        #expect(block.contains("result.totalScore"))
        #expect(block.contains("Self.bandLabel(instrument: result.instrument, band: result.severityBand)"))
        #expect(source.contains("mentalHealth.result.totalScore"))
    }

    // MARK: - The preventive-care sheet that starts a check-in

    @Test("a screening reminder's sheet keeps the score chart behind 'Verlauf'")
    func vorsorgeScreeningChartBehindHistory() throws {
        let source = try Phase8SourceScan.stripped(Self.vorsorge)
        let body = try #require(Phase8SourceScan.member(named: "private func screeningBody", in: source))
        let link = try #require(body.range(of: "NavigationLink"))
        let chart = try #require(body.range(of: "chart(model:"))
        #expect(link.lowerBound < chart.lowerBound)
        #expect(body.contains("\"vorsorge.detail.history\""))
    }
}
