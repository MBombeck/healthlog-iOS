import Foundation
@testable import HealthLog
import SwiftUI
import Testing
#if canImport(UIKit)
    import UIKit
#endif

/// **The compact score row at the head of Insights.**
///
/// Decided 27 Nov on the mockup "A, kompakt ohne Verlauf": one row of
/// equally wide, equally tall tiles, each a ring with its number, the short
/// name and one line. The line is empty for a score with a band and says
/// "nicht von heute", "Gerätewert" or the cycle day otherwise. No band word
/// and no course on a tile; the course stands on every score's page, in the
/// same place.
@Suite("Insights score row: compact tiles without course")
struct InsightsScoreRowTests {
    private let decoder = JSONDecoder.hlDefault

    // MARK: - The states of a tile

    @Test("a score with a band: the ring in the band, the number, and an empty line")
    func bandTile() {
        for (band, tone) in [("green", HLScoreBand.good), ("yellow", .fair), ("red", .low)] {
            let tile = InsightsScoreTileModel.derived(ScoreRowFixture.dto("READINESS", band: band), contract: true)
            #expect(tile.dial == .score(fraction: 0.78, value: "78", tone: .band(tone), isLoad: false))
            #expect(tile.line == nil, "a score with a band keeps its line empty (\(band))")
        }
        // The health score: the band of the number, and nothing under the name,
        // also where the server names what set the band.
        let setter = HealthScore(score: 74, band: .yellow, delta: nil, bandSetterLine: "Blutdruck: außerhalb des Referenzbereichs")
        let tile = InsightsScoreTileModel.health(setter)
        #expect(tile.dial == .score(fraction: 0.74, value: "74", tone: .band(.fair), isLoad: false))
        #expect(tile.line == nil)
        // An estimate says so on its page, not on the tile; a device's value says so here, with a band as well.
        #expect(InsightsScoreTileModel.derived(ScoreRowFixture.dto("STRESS_SCORE", origin: "estimate"), contract: true).line == nil)
        #expect(InsightsScoreTileModel.derived(ScoreRowFixture.dto("RECOVERY_SCORE", origin: "device"), contract: true).line
            == String(localized: "insights.scores.origin.device"))
        #expect(InsightsScoreTileModel.derived(ScoreRowFixture.dto("STRESS_SCORE", origin: "computed"), contract: true).line == nil)
    }

    @Test("a score without a band: the neutral ring; the line says whose number it is, or nothing")
    func neutralTile() {
        let plain = InsightsScoreTileModel.derived(ScoreRowFixture.dto("STRESS_SCORE", score: 38, band: nil), contract: true)
        #expect(plain.dial == .score(fraction: 0.38, value: "38", tone: .neutral, isLoad: true))
        #expect(plain.line == nil)
        let estimate = InsightsScoreTileModel.derived(
            ScoreRowFixture.dto("STRESS_SCORE", score: 38, band: nil, origin: "estimate"),
            contract: true
        )
        // "Schätzwert" stands on the score's page (the detail's origin line), never on the tile.
        #expect(estimate.line == nil)
        #expect(ScoreDetailModel.derived(
            ScoreRowFixture.dto("STRESS_SCORE", score: 38, band: nil, origin: "estimate"),
            assessment: nil,
            contract: true
        )
        .origin.label == String(localized: "insights.scores.origin.estimate"))
    }

    @Test("a score that rests on an earlier day: the track alone, no number, 'nicht von heute'")
    func notFromTodayTile() {
        let tile = InsightsScoreTileModel.derived(
            ScoreRowFixture.dto("RECOVERY_SCORE", score: 81, fresh: false, asOfDay: "2026-11-24"),
            contract: true
        )
        #expect(tile.dial == .score(fraction: 0, value: nil, tone: .notToday, isLoad: false))
        #expect(tile.line == String(localized: "insights.derived.scoreRing.notToday"))
        // The number and its day are not on the tile; VoiceOver still hears them.
        #expect(!tile.name.contains("81"))
        #expect(tile.spokenDetail?.contains("81") == true)
    }

    @Test("a device's own strain: its number on its scale in the neutral ring, 'Gerätewert' under the name")
    func deviceValueTile() {
        let tile = InsightsScoreTileModel.derived(
            ScoreRowFixture.dto("STRAIN_SCORE", score: 59, band: "yellow", device: .init(value: 12.4, scaleMax: 21), origin: "device"),
            contract: true
        )
        guard case let .score(fraction, value, tone, isLoad) = tile.dial else {
            Issue.record("a strain draws the score ring")
            return
        }
        #expect(abs(fraction - 12.4 / 21) < 0.0001)
        #expect(value == HLNumberFormat.decimal(12.4, fractionDigits: 1))
        #expect(tone == .neutral && isLoad)
        #expect(tile.line == String(localized: "insights.scores.origin.device"))
        // A server before the origin key: the device's reading alone says so.
        let older = InsightsScoreTileModel.derived(
            ScoreRowFixture.dto("STRAIN_SCORE", score: 59, band: "yellow", device: .init(value: 12.4, scaleMax: 21)),
            contract: false
        )
        #expect(older.line == String(localized: "insights.scores.origin.device"))
    }

    @Test("the cycle: its own dial with the day in the centre, 'Tag 14 von 28' under the name")
    func cycleTile() throws {
        let tile = try #require(InsightsScoreTileModel.cycle(verdict: ScoreRowFixture.verdict(), prediction: nil, stillLearning: false))
        #expect(tile.id == InsightsScoreTileModel.cycleID)
        #expect(tile.name == String(localized: "cycle.home.title"))
        #expect(tile.line == String(localized: "insights.scores.cycleDayOf \(14) \(28)"))
        guard case let .cycle(ring, day) = tile.dial else {
            Issue.record("the cycle draws its own dial")
            return
        }
        #expect(day == "14")
        #expect(ring.cycleLengthDays == 28 && ring.dayOfCycle == 14)
        // The centre of the cycle ring itself stays empty: the tile sets the day like a score's number.
        #expect(ring.centerTitle.isEmpty && ring.centerSubtitle.isEmpty)
        // Never a countdown, still learning or not: the card further down words that.
        let learning = try #require(InsightsScoreTileModel.cycle(verdict: ScoreRowFixture.verdict(), prediction: nil, stillLearning: true))
        #expect(learning.line == tile.line && learning.spokenLabel == tile.spokenLabel)
    }

    @Test("without a cycle day, a phase or a length there is no cycle tile, and never one alone under 'Scores'")
    func cycleTileGates() throws {
        let unknown = try decoder.decode(CycleVerdictDTO.self, from: Data(#"""
        {"state":"OVERDUE","dayOfCycle":null,"cycleLength":28,"phase":null,"spans":[],
         "cycleStartDate":"2026-06-01","overdueDays":3,"daysUntilNext":null,
         "fertileWindow":{"start":null,"end":null,"active":false}}
        """#.utf8))
        #expect(InsightsScoreTileModel.cycle(verdict: unknown, prediction: nil, stillLearning: false) == nil)

        let cycle = try #require(InsightsScoreTileModel.cycle(verdict: ScoreRowFixture.verdict(), prediction: nil, stillLearning: false))
        #expect(InsightsScoreHead.tiles(metrics: [], healthScore: nil, cycle: cycle).isEmpty)
        let row = InsightsScoreHead.tiles(
            metrics: [ScoreRowFixture.dto("READINESS"), ScoreRowFixture.dto("STRESS_SCORE")],
            healthScore: ScoreRowFixture.health,
            optional: InsightsScoreHead.optionalIDs,
            cycle: cycle
        )
        #expect(row.map(\.id) == ["READINESS", "HEALTH_SCORE", "STRESS_SCORE", "CYCLE"])
    }

    @Test("the German words under the name are the mockup's")
    func germanLines() throws {
        let catalog = try ScoreSurfaceTests.catalog()
        #expect(ScoreSurfaceTests.value(catalog, "insights.scores.heading", "de") == "Scores")
        #expect(ScoreSurfaceTests.value(catalog, "insights.scores.cycleDayOf %lld %lld", "de") == "Tag %1$lld von %2$lld")
        #expect(ScoreSurfaceTests.value(catalog, "insights.derived.scoreRing.notToday", "de") == "nicht von heute")
        #expect(ScoreSurfaceTests.value(catalog, "insights.scores.origin.device", "de") == "Gerätewert")
        for language in ["de", "en", "nl", "ko", "es"] {
            for key in ["insights.scores.heading", "insights.scores.cycleDayOf %lld %lld"] {
                #expect(ScoreSurfaceTests.value(catalog, key, language)?.isEmpty == false, "\(key) [\(language)]")
            }
        }
    }

    // MARK: - VoiceOver

    @Test("a tile speaks name, number and band, or 'not from today' with the last value")
    func spokenLabels() throws {
        let good = InsightsScoreTileModel.derived(ScoreRowFixture.dto("READINESS"), contract: true)
        let statement = String(localized: "\(InsightsDerivedCopy.title(for: "READINESS")) \("78") of 100")
        #expect(good.spokenLabel == "\(statement), \(HLScoreBand.good.word(isLoad: false))")
        // A load's band reads low to high.
        let stress = InsightsScoreTileModel.derived(ScoreRowFixture.dto("STRESS_SCORE", score: 84, band: "red"), contract: true)
        #expect(stress.spokenLabel.hasSuffix(", \(HLScoreBand.low.word(isLoad: true))"))

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let staleDTO = ScoreRowFixture.dto("READINESS", score: 81, fresh: false, asOfDay: "2026-11-24")
        let stale = InsightsScoreTileModel.derived(staleDTO, contract: true, calendar: calendar)
        let lastOn = try #require(WellnessScorePresentation.lastOnText(staleDTO, calendar: calendar))
        #expect(stale.spokenLabel
            == "\(InsightsDerivedCopy.title(for: "READINESS")), \(String(localized: "insights.derived.scoreRing.notToday")). \(lastOn)")

        let health = InsightsScoreTileModel.health(ScoreRowFixture.health)
        #expect(health.spokenLabel
            == "\(String(localized: "\(String(localized: "Health score")) \("74") of 100")), \(HLScoreBand.good.word(isLoad: false))")

        let device = InsightsScoreTileModel.derived(
            ScoreRowFixture.dto("STRAIN_SCORE", score: 59, device: .init(value: 12.4, scaleMax: 21), origin: "device"),
            contract: true
        )
        #expect(device.spokenLabel
            .hasPrefix("\(InsightsDerivedCopy.title(for: "STRAIN_SCORE")), \(String(localized: "insights.scores.origin.device"))"))
        #expect(device.spokenLabel.contains("21"))

        let cycle = try #require(InsightsScoreTileModel.cycle(verdict: ScoreRowFixture.verdict(), prediction: nil, stillLearning: false))
        #expect(cycle.spokenLabel
            .hasPrefix("\(String(localized: "cycle.home.title")), \(String(localized: "insights.scores.cycleDayOf \(14) \(28)"))"))
    }

    // MARK: - The short name

    private func sleepScore(_ shortLabel: String) throws -> DerivedMetricDTO {
        try decoder.decode(DerivedMetricDTO.self, from: Data(#"""
        {"metric":"SLEEP_SCORE","status":"ok","value":{"score":64,"band":"yellow"\#(shortLabel)},
         "coverage":{"requiredInputs":1,"presentInputs":1,"historyDays":14,"missing":[]},
         "provenance":{"inputs":[],"source":"DAY","windowDays":30,"computedAt":"2026-11-25T06:00:00Z"},
         "reason":null}
        """#.utf8))
    }

    @Test("with the server's key the tile shows the score's shortLabel")
    func shortLabelWithKey() throws {
        let dto = try sleepScore(#","shortLabel":"Schlafscore kurz""#)
        #expect(dto.value?.shortLabel?.raw == "Schlafscore kurz")
        let tile = InsightsScoreTileModel.derived(dto, contract: true, shortLabels: true)
        #expect(tile.name == "Schlafscore kurz")
        // VoiceOver keeps the full name.
        #expect(tile.statement.hasPrefix(InsightsDerivedCopy.title(for: "SLEEP_SCORE")))
        // The field survives the cache round trip.
        let again = try decoder.decode(DerivedMetricDTO.self, from: JSONEncoder.hlDefault.encode(dto))
        #expect(again.value?.shortLabel?.raw == "Schlafscore kurz")

        let score = try decoder.decode(
            HealthScore.self,
            from: Data(#"{"score":74,"band":"green","delta":null,"shortLabel":"Gesundheit"}"#.utf8)
        )
        #expect(InsightsScoreTileModel.health(score, shortLabels: true).name == "Gesundheit")
        #expect(score.withCompositionNoticeDismissed().shortLabel == "Gesundheit")
        // The head hands the key on to every tile.
        #expect(InsightsScoreHead.model(for: .derived(dto), contract: true, shortLabels: true).name == "Schlafscore kurz")
        #expect(InsightsScoreHead.model(for: .health(score), contract: true, shortLabels: true).name == "Gesundheit")
    }

    @Test("without the key the tile keeps the name it had, whatever the payload carries")
    func shortLabelWithoutKey() throws {
        let dto = try sleepScore(#","shortLabel":"Schlafscore kurz""#)
        #expect(InsightsScoreTileModel.derived(dto, contract: true, shortLabels: false).name == InsightsDerivedCopy
            .title(for: "SLEEP_SCORE"))
        let score = try decoder.decode(
            HealthScore.self,
            from: Data(#"{"score":74,"band":"green","delta":null,"shortLabel":"Gesundheit"}"#.utf8)
        )
        #expect(InsightsScoreTileModel.health(score, shortLabels: false).name == String(localized: "Health score"))
        #expect(InsightsScoreHead.model(for: .derived(dto), contract: true, shortLabels: false).name
            == InsightsDerivedCopy.title(for: "SLEEP_SCORE"))
        // A 1.49 payload: no field, no key, the names of before for every score.
        for id in InsightsScoreHead.derivedIDs + InsightsScoreHead.optionalIDs {
            #expect(InsightsScoreTileModel.derived(ScoreRowFixture.dto(id), contract: false, shortLabels: false).name
                == InsightsDerivedCopy.title(for: id))
        }
    }

    @Test("with the key but without the field the tile keeps its name; a field of another shape never costs the score")
    func shortLabelMissingInSpiteOfKey() throws {
        let title = InsightsDerivedCopy.title(for: "SLEEP_SCORE")
        for missing in ["", #","shortLabel":null"#, #","shortLabel":"  ""#, #","shortLabel":7"#, #","shortLabel":{"de":"x"}"#] {
            let dto = try sleepScore(missing)
            #expect(dto.value?.score == 64, "\(missing)")
            #expect(InsightsScoreTileModel.derived(dto, contract: true, shortLabels: true).name == title, "\(missing)")
        }
        let plain = try decoder.decode(HealthScore.self, from: Data(#"{"score":74,"band":"green","delta":null}"#.utf8))
        #expect(InsightsScoreTileModel.health(plain, shortLabels: true).name == String(localized: "Health score"))
        let odd = try decoder.decode(HealthScore.self, from: Data(#"{"score":74,"band":"green","delta":null,"shortLabel":[1]}"#.utf8))
        #expect(odd.score == 74)
        #expect(InsightsScoreTileModel.health(odd, shortLabels: true).name == String(localized: "Health score"))
    }

    @Test("the key is the server's and is remembered among the known ones")
    func shortLabelKey() {
        #expect(ServerFeatureKey.insightsScoreShortLabels.rawValue == "insights.scores-short-labels")
        let listed = ServerFeatureKeys.joined(["insights.scores-short-labels", "daily.morning"])
        #expect(ServerFeatureKeys.isOpen(.insightsScoreShortLabels, in: listed))
        #expect(!ServerFeatureKeys.isOpen(.insightsScoreShortLabels, in: ServerFeatureKeys.joined(["insights.score-origin"])))
        #expect(!ServerFeatureKeys.isOpen(.insightsScoreShortLabels, in: nil))
    }

    @Test("the glossary names are whole: 'Schlafscore', never 'Schlaf' alone, and no short form is written in the code")
    func noShortFormsInTheApp() throws {
        let catalog = try ScoreSurfaceTests.catalog()
        #expect(ScoreSurfaceTests.value(catalog, "Sleep score", "de") == "Schlafscore")
        #expect(ScoreSurfaceTests.value(catalog, "Health score", "de") == "Gesundheitsscore")
        #expect(ScoreSurfaceTests.value(catalog, "Readiness", "de") == "Bereitschaft")
        // The tile's name comes from the DTO or the glossary function, from no literal of its own.
        for file in ScoreRowSources.tile {
            let code = try ScoreRowSources.code(file)
            for literal in ["\"Schlaf\"", "\"Sleep\"", "\"Gesundheit\"", "\"Health\""] {
                #expect(!code.contains(literal), "\(file) writes the short form \(literal)")
            }
        }
        let model = try ScoreRowSources.code("Sub/InsightsScoreTileModel.swift")
        #expect(model.contains("name(shortLabel: dto.shortLabel ?? dto.value?.shortLabel?.raw, shortLabels: shortLabels, fallback: title)"))
        #expect(model.contains("name(shortLabel: score.shortLabel, shortLabels: shortLabels, fallback: title)"))
    }

    // MARK: - The row's widths

    /// Column widths: the window widths of the adaptive-layout list minus the
    /// page margins.
    private static let columns: [CGFloat] = [288, 370, 408, 434, 508, 637, 712, 802, 1000, 1101, 1344]

    @Test("every tile of a row has the same width, at least the ring, at most the cap")
    func rowWidths() {
        for width in Self.columns {
            for count in 1 ... 7 {
                let row = InsightsScoreRowLayout.row(width: width, count: count)
                #expect(row.tileWidth >= InsightsScoreTile.ringDiameter, "\(width) x \(count)")
                #expect(row.tileWidth <= InsightsScoreRowLayout.maximumTileWidth, "\(width) x \(count)")
                // A tile that scrolls has the minimum of the band where the
                // width gives it three in view; otherwise three stand anyway.
                if !row.scrolls, count > 3 {
                    #expect(row.tileWidth >= HLTileRole.ring.minimumWidth - 0.001, "\(width) x \(count)")
                }
            }
        }
    }

    @Test("up to three tiles always share the row, whatever the width")
    func threeShareTheRow() {
        for width in Self.columns {
            for count in 1 ... 3 {
                #expect(!InsightsScoreRowLayout.row(width: width, count: count).scrolls, "\(width) x \(count)")
            }
        }
    }

    @Test("where every tile fits they share the row and nothing scrolls")
    func rowThatFits() {
        // Three scores on a phone: side by side, the whole column.
        let phone = InsightsScoreRowLayout.row(width: 370, count: 3)
        #expect(!phone.scrolls)
        #expect(abs(phone.tileWidth * 3 + InsightsScoreRowLayout.gap * 2 - 370) < 0.01)
        // Seven tiles on a wide iPad column: all of them, none cut.
        for width: CGFloat in [1000, 1344] {
            let row = InsightsScoreRowLayout.row(width: width, count: 7)
            #expect(!row.scrolls, "\(width)")
            #expect(row.tileWidth * 7 + InsightsScoreRowLayout.gap * 6 <= width + 0.01, "\(width)")
        }
        // Few scores on a wide window: the tiles stop growing at the ring
        // role's cap and the short row stands centred.
        #expect(InsightsScoreRowLayout.row(width: 1000, count: 3).tileWidth == HLLayout.tileMaxWidth)
    }

    @Test("a row that scrolls shows whole tiles and a part of the next one at the edge")
    func rowThatScrolls() {
        for width: CGFloat in [343, 361, 370, 408, 508, 637] {
            for count in 5 ... 7 {
                let row = InsightsScoreRowLayout.row(width: width, count: count)
                guard row.scrolls else { continue }
                // What the window shows of the row: the column and the page margin beside it.
                let visible = width + HLLayout.pageMargin
                let pitch = row.tileWidth + InsightsScoreRowLayout.gap
                let whole = (visible / pitch).rounded(.down)
                let part = (visible - whole * pitch) / row.tileWidth
                #expect(whole >= 3, "\(width) x \(count): only \(whole) whole tiles")
                #expect(part > 0.15 && part < 0.9, "\(width) x \(count): the next tile shows \(part)")
            }
        }
        // The phone the mockup shows (402 pt): three tiles and a part of the fourth.
        let phone = InsightsScoreRowLayout.row(width: 370, count: 7)
        #expect(phone.scrolls)
        #expect(((370 + HLLayout.pageMargin) / (phone.tileWidth + InsightsScoreRowLayout.gap)).rounded(.down) == 3)
    }

    @Test("a larger text size widens the minimum; three tiles stay in view")
    func rowAtLargerText() {
        #expect(InsightsScoreRowLayout.bandMinimum(InsightsScoreRowLayout.minimumTileWidth) == HLTileRole.ring.minimumWidth)
        #expect(InsightsScoreRowLayout.bandMinimum(150) == 150)
        let row = InsightsScoreRowLayout.row(width: 1000, count: 7, minimum: 150)
        #expect(row.scrolls && row.tileWidth >= 150)
        // Nothing to lay out: no division by nothing; unmeasured, more than
        // three scroll with three in view.
        #expect(!InsightsScoreRowLayout.row(width: 0, count: 3).scrolls)
        #expect(InsightsScoreRowLayout.row(width: 0, count: 6).scrolls)
        #expect(!InsightsScoreRowLayout.row(width: 370, count: 0).scrolls)
    }

    // MARK: - Navigation

    @Test("a tap opens the score's own page; the cycle's tile its page")
    func destinations() throws {
        let readiness = ScoreRowFixture.dto("READINESS")
        #expect(InsightsScoreTileModel.derived(readiness, contract: true).destination == .score(.derived(readiness)))
        #expect(InsightsScoreTileModel.health(ScoreRowFixture.health).destination == .score(.healthScore))
        let cycle = try #require(InsightsScoreTileModel.cycle(verdict: ScoreRowFixture.verdict(), prediction: nil, stillLearning: false))
        #expect(cycle.destination == .cycle)
        // Every tile of the head keeps its destination through the head's own mapping.
        for tile in InsightsScoreHead.tiles(
            metrics: InsightsScoreHead.derivedIDs.map { ScoreRowFixture.dto($0) } + InsightsScoreHead.optionalIDs
                .map { ScoreRowFixture.dto($0) },
            healthScore: ScoreRowFixture.health,
            optional: InsightsScoreHead.optionalIDs,
            cycle: cycle
        ) {
            let model = InsightsScoreHead.model(for: tile, contract: true, shortLabels: false)
            #expect(model.id == tile.id)
            switch tile {
            case let .derived(dto): #expect(model.destination == .score(.derived(dto)))
            case .health: #expect(model.destination == .score(.healthScore))
            case .cycle: #expect(model.destination == .cycle)
            }
        }
    }

    @Test("the head presents the one score sheet, the tile pushes the cycle page")
    func navigationInTheSources() throws {
        let head = try ScoreRowSources.code("Sub/InsightsScoreHead.swift")
        #expect(head.contains("InsightsScoreTile(model: model, ringDiameter: ringDiameter, nameLines: nameLines) { detail = $0 }"))
        #expect(head.contains(".sheet(item: $detail)"))
        #expect(head.contains("InsightsScoreDetailRoute(detail: detail"))
        let tile = try ScoreRowSources.code("Sub/InsightsScoreRingCards.swift")
        #expect(tile.contains("onOpen(detail)"))
        #expect(tile.contains("NavigationLink {\n                    CycleScreen()"))
        // The route draws the shared page for both kinds.
        let route = try ScoreRowSources.code("Sub/ScoreDetailPage.swift")
        #expect(route.contains("WellnessScoreDetailSheet(dto: dto"))
        #expect(route.contains("InsightsHealthScoreSheet(onSelectMetric: onSelectMetric)"))
    }
}

/// **What a score row tile must never show, and where the course stands.**
///
/// The course of every score stands on its page, in the same place; no tile
/// draws one and no tile paints a band word. The five states of a tile are
/// equally wide and equally tall.
@Suite("Insights score row: guards against course and band word, equal tiles")
struct InsightsScoreRowGuardTests {
    // MARK: - The course stands on every score's page

    private static let course: [Double] = (0 ..< 30).map { 60 + Double($0 % 7) }

    @Test("every score's page shows its 30-day course, in the same place")
    func courseOnEveryPage() {
        var models = (InsightsScoreHead.derivedIDs + InsightsScoreHead.optionalIDs).map { id in
            ScoreDetailModel.derived(ScoreRowFixture.dto(id, series: Self.course), assessment: nil, contract: true)
        }
        // A device's own value and a stale score keep their course, too.
        models.append(.derived(
            ScoreRowFixture.dto("STRAIN_SCORE", series: Self.course, device: .init(value: 12.4, scaleMax: 21), origin: "device"),
            assessment: nil,
            contract: true
        ))
        models.append(.derived(ScoreRowFixture.dto("READINESS", fresh: false, asOfDay: "2026-11-24", series: Self.course), assessment: nil))
        models.append(.health(ScoreRowFixture.health, report: nil, history: Self.course))
        #expect(models.count == 8)
        for model in models {
            #expect(model.course?.series == Self.course, "\(model.id) has no course")
            #expect(model.course?.windowDays == 30, "\(model.id)")
            #expect(model.course?.caption == String(localized: "insights.scores.historyWindow \(30)"))
            // The same place on every page: directly before what the score is.
            let sections = model.sections
            #expect(sections.filter { $0 == .course }.count == 1, "\(model.id)")
            #expect(sections.suffix(2) == [.course, .whatIs], "\(model.id): \(sections)")
        }
    }

    @Test("a score without a series (a 1.49 server) shows no empty course")
    func noCourseWithoutSeries() {
        let model = ScoreDetailModel.derived(ScoreRowFixture.dto("READINESS"), assessment: nil)
        #expect(model.course == nil)
        #expect(!model.sections.contains(.course))
        #expect(ScoreDetailModel.health(ScoreRowFixture.health, report: nil).course == nil)
        #expect(ScoreDetailModel.health(ScoreRowFixture.health, report: nil, history: [70]).course == nil)
    }

    @Test("the page draws the course itself with the one chart; no score sheet draws one of its own")
    func courseIsThePagesPart() throws {
        let page = try ScoreRowSources.code("Sub/ScoreDetailPage.swift")
        #expect(page.contains("case .course: course"))
        #expect(page.components(separatedBy: "HLSparkline(").count == 2, "the page draws the course once, with HLSparkline")
        #expect(page.contains("insights.scoreSheet.course"))
        for file in ["Sub/WellnessScoreDetailSheet.swift", "Sub/InsightsHealthScoreSheet.swift"] {
            let code = try ScoreRowSources.code(file)
            for own in ["HLSparkline(", "Chart", "ScoreCourse("] {
                #expect(!code.contains(own), "\(file) draws a course of its own: \(own)")
            }
        }
        // The health score hands the course to the model like every other score.
        #expect(try ScoreRowSources.code("Sub/InsightsHealthScoreSheet.swift").contains("history: store.history"))
    }

    // MARK: - Guards: no course and no band word on a tile

    @Test("no tile draws a course: no chart, no series, no history window")
    func noCourseOnATile() throws {
        for file in ScoreRowSources.tile {
            let code = try ScoreRowSources.code(file)
            for course in ["HLSparkline", "Chart", "ScoreCourse", ".series", "historyWindow", "healthHistory", "LineMark", "Path("] {
                #expect(!code.contains(course), "\(file) reaches a course: \(course)")
            }
        }
        // The slot no longer reads the health score's history for a tile.
        let head = try ScoreRowSources.code("Sub/InsightsScoreHead.swift")
        #expect(!head.contains("healthScoreStore.history"))
        // The wide tiles with ring beside course are gone and stay gone.
        let root = ScoreRowSources.root().deletingLastPathComponent().deletingLastPathComponent()
        let enumerator = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        var files = 0
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            files += 1
            let code = try ScoreRowSources.code(of: String(contentsOf: url, encoding: .utf8))
            for retired in [
                "ScoreRingRowFace",
                "ScoreTileFace",
                "ScoreTileHistory",
                "ScoreRingTileFace",
                "HealthScoreRingCard",
                "ScoreOriginBadge"
            ] {
                #expect(!code.contains(retired), "\(url.lastPathComponent): \(retired) is back")
            }
        }
        #expect(files > 1000, "only \(files) sources found: the path is wrong, the guard would pass on nothing")
    }

    @Test("no tile paints a band word: neither the sources nor any text of a tile with a band")
    func noBandWordOnATile() throws {
        for file in ScoreRowSources.tile {
            let code = try ScoreRowSources.code(file)
            for word in ["scoreRing.band", "loadBand", "spokenWord(", ".word(", "bandWord", "BandWord"] {
                #expect(!code.contains(word), "\(file) reaches a band word: \(word)")
            }
        }
        let words = Set(HLScoreBand.allCases.flatMap { [$0.word(isLoad: false), $0.word(isLoad: true)] })
        for metric in InsightsScoreHead.derivedIDs + InsightsScoreHead.optionalIDs {
            for band in ["green", "yellow", "red"] {
                for origin: DerivedMetricDTO.WireToken? in [nil, "estimate", "device", "computed"] {
                    let tile = InsightsScoreTileModel.derived(ScoreRowFixture.dto(metric, band: band, origin: origin), contract: true)
                    #expect(!words.contains(tile.name))
                    #expect(tile.line.map(words.contains) != true, "\(metric) \(band) shows \(tile.line ?? "")")
                    // Only a device's value has a line beside its band.
                    if origin != "device" { #expect(tile.line == nil) }
                }
            }
        }
        // The card draws three texts: the name, the invisible lines that hold its room, and the line.
        let cards = try ScoreRowSources.code("Sub/InsightsScoreRingCards.swift")
        let start = try #require(cards.range(of: "struct InsightsScoreTileCard")?.lowerBound)
        let end = try #require(cards.range(of: "struct ScoreRingTileLabel")?.lowerBound)
        let texts = cards[start ..< end].components(separatedBy: " Text(verbatim:").count - 1
        #expect(texts == 3, "the tile card draws \(texts) texts")
    }

    // MARK: - Equal width and height

    @Test("the names of a row take the lines of its longest: two with a name of several words, else one")
    func nameLines() {
        #expect(InsightsScoreTile.nameLines(for: ["Bereitschaft", "Schlafscore", "Gesundheitsscore"]) == 1)
        #expect(InsightsScoreTile.nameLines(for: ["Readiness", "Sleep score"]) == 2)
        #expect(InsightsScoreTile.nameLines(for: []) == 1)
    }

    #if canImport(UIKit) && !SWIFT_PACKAGE

        /// The size a tile face takes at `width`, laid out by UIKit.
        @MainActor
        private static func size(
            _ model: InsightsScoreTileModel,
            width: CGFloat,
            nameLines: Int = 1,
            typeSize: DynamicTypeSize = .large
        ) -> CGSize {
            let host = UIHostingController(
                rootView: InsightsScoreTileCard(model: model, nameLines: nameLines)
                    .frame(width: width)
                    .fixedSize(horizontal: false, vertical: true)
                    .dynamicTypeSize(typeSize)
            )
            return host.sizeThatFits(in: CGSize(width: width, height: 2000))
        }

        @MainActor
        @Test("the five states of a tile are equally wide and equally tall, at every text size of the row")
        func equalSize() throws {
            let models = try ScoreRowFixture.states()
            #expect(models.count == 5)
            // The row hands every tile the lines of its longest name; both cases are held.
            let rowLines = InsightsScoreTile.nameLines(for: models.map(\.name))
            for typeSize in [DynamicTypeSize.small, .large, .xxxLarge] {
                for (width, nameLines) in [(100, rowLines), (110, rowLines), (110, 2), (136, rowLines), (168, 2)] as [(CGFloat, Int)] {
                    let sizes = models.map { Self.size($0, width: width, nameLines: nameLines, typeSize: typeSize) }
                    let first = try #require(sizes.first)
                    #expect(first.height > InsightsScoreTile.ringDiameter, "the tile was not laid out")
                    for (model, size) in zip(models, sizes) {
                        #expect(abs(size.width - width) < 0.5, "\(model.id) is \(size.width) wide at \(width)")
                        #expect(
                            abs(size.height - first.height) < 0.5,
                            "\(model.id) is \(size.height) tall, the first \(first.height) (\(typeSize), \(nameLines) lines)"
                        )
                    }
                }
            }
        }

        @MainActor
        @Test("an empty line keeps its room: a tile with a band is as tall as one that says 'nicht von heute'")
        func emptyLineKeepsItsRoom() {
            let band = Self.size(.derived(ScoreRowFixture.dto("READINESS"), contract: true), width: 110)
            let stale = Self.size(
                .derived(ScoreRowFixture.dto("READINESS", fresh: false, asOfDay: "2026-11-24"), contract: true),
                width: 110
            )
            #expect(abs(band.height - stale.height) < 0.5)
        }

    #endif
}

/// The Insights sources the guards read.
enum ScoreRowSources {
    nonisolated static func root(file: String = #filePath) -> URL {
        // <repo>/HealthLogTests/Screens/Insights/<this file> → <repo>/HealthLog/Screens/Insights
        URL(fileURLWithPath: file)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("HealthLog/Screens/Insights")
            .resolvingSymlinksInPath()
    }

    /// The source at `relative` without its comments, so a rule named in a
    /// doc comment is not taken for a use.
    static func code(_ relative: String) throws -> String {
        try code(of: String(contentsOf: root().appendingPathComponent(relative), encoding: .utf8))
    }

    static func code(of source: String) -> String {
        source
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> Substring in
                guard let range = line.range(of: "//") else { return line }
                return line[line.startIndex ..< range.lowerBound]
            }
            .joined(separator: "\n")
    }

    /// The sources that make a tile of the row.
    static let tile = [
        "Sub/InsightsScoreHead.swift",
        "Sub/InsightsScoreRingCards.swift",
        "Sub/InsightsScoreTileModel.swift",
        "Sub/InsightsCycleDial.swift"
    ]
}

/// The scores and the cycle the row suites build their tiles from.
enum ScoreRowFixture {
    static func dto(
        _ metric: String,
        score: Double = 78,
        band: String? = "green",
        fresh: Bool? = nil,
        asOfDay: String? = nil,
        series: [Double]? = nil,
        device: DerivedMetricDTO.Value.DeviceReading? = nil,
        origin: DerivedMetricDTO.WireToken? = nil
    ) -> DerivedMetricDTO {
        DerivedMetricDTO(
            metric: metric,
            status: "ok",
            value: .init(score: score, band: band, asOfDay: asOfDay, fresh: fresh, series: series, device: device, origin: origin),
            coverage: .init(requiredInputs: 2, presentInputs: 2, historyDays: 30, missing: []),
            confidence: .init(score: 80, band: "high"),
            provenance: .init(inputs: [], source: "DAY", windowDays: 30, computedAt: Date(timeIntervalSince1970: 0)),
            reason: nil
        )
    }

    static let health = HealthScore(score: 74, band: .green, delta: nil)

    static func verdict() throws -> CycleVerdictDTO {
        try JSONDecoder.hlDefault.decode(CycleVerdictDTO.self, from: Data(#"""
        {"state":"IN_CYCLE","dayOfCycle":14,"cycleLength":28,"phase":"OVULATORY",
         "spans":[{"phase":"MENSTRUAL","fraction":0.18},{"phase":"FOLLICULAR","fraction":0.29},
                  {"phase":"OVULATORY","fraction":0.07},{"phase":"LUTEAL","fraction":0.46}],
         "cycleStartDate":"2026-06-01","overdueDays":null,"daysUntilNext":14,
         "fertileWindow":{"start":null,"end":null,"active":false}}
        """#.utf8))
    }

    /// The five states a tile has: a band, no band, not from today, a
    /// device's own value, the cycle.
    static func states() throws -> [InsightsScoreTileModel] {
        try [
            .derived(dto("READINESS"), contract: true),
            .derived(dto("STRESS_SCORE", score: 38, band: nil), contract: true),
            .derived(dto("RECOVERY_SCORE", score: 81, fresh: false, asOfDay: "2026-11-24"), contract: true),
            .derived(
                dto("STRAIN_SCORE", score: 59, band: "yellow", device: .init(value: 12.4, scaleMax: 21), origin: "device"),
                contract: true
            ),
            #require(InsightsScoreTileModel.cycle(verdict: verdict(), prediction: nil, stillLearning: false))
        ]
    }
}
