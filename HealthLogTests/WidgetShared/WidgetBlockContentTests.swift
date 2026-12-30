import Foundation
@testable import HealthLog
import SwiftUI
import Testing
import WidgetKit

/// The content the shared widget blocks draw on the iPhone and the Watch
/// (#367): what is shown, what is spoken, and what stays hidden.
@Suite("Widget blocks: content (#367)")
struct WidgetBlockContentTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .current
        return calendar
    }

    private func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, year: Int = 2026) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)))
    }

    private func age(_ recorded: Date, now: Date, language: String = "de_DE") -> String {
        let locale = Locale(identifier: language)
        return WidgetReadingAge.text(for: recorded, now: now, calendar: calendar, locale: locale) {
            HLTimeFormat.shortTime($0, locale: locale, timeZone: calendar.timeZone)
        }
    }

    @Test("Today reads as a clock time, yesterday carries its word, older ones their day")
    func ageOfAReading() throws {
        let now = try date(12, 23, 14)
        #expect(try age(date(12, 23, 8, 5), now: now) == "08:05")
        #expect(try age(date(12, 22, 19, 40), now: now) == "gestern 19:40")
        #expect(try age(date(12, 12, 9), now: now).hasPrefix("12. Dez"))
        #expect(try !age(date(12, 12, 9), now: now).contains("2026"))
        #expect(try age(date(12, 30, 9, year: 2025), now: now).contains("2025"))
    }

    @Test("Ten minutes across midnight is already yesterday")
    func ageAcrossMidnight() throws {
        #expect(try age(date(12, 22, 23, 55), now: date(12, 23, 0, 5)) == "gestern 23:55")
    }

    @Test("A stamp ahead of the clock reads as now")
    func ageInTheFuture() throws {
        let now = try date(12, 23, 14)
        #expect(age(now.addingTimeInterval(4 * 3600), now: now) == "14:00")
    }

    @Test("Blood pressure splits into two lines, in mmHg and in kPa")
    func bloodPressurePair() {
        #expect(WidgetReadingContent.pair(kindRaw: "bloodPressure", value: "128/82") == .init(upper: "128", lower: "82"))
        #expect(WidgetReadingContent.pair(kindRaw: "bloodPressure", value: "17,1/10,9") == .init(upper: "17,1", lower: "10,9"))
        #expect(MetricKind.bloodPressure.rawValue == "bloodPressure")
    }

    @Test("Anything else stays on one line", arguments: ["—", "128", "128/", "128/—", "1/2/3"])
    func noPair(value: String) {
        #expect(WidgetReadingContent.pair(kindRaw: "bloodPressure", value: value) == nil)
        #expect(WidgetReadingContent.pair(kindRaw: "weight", value: "128/82") == nil)
    }

    @Test("Hidden values are not spoken either")
    func spokenWhileHidden() {
        let reading = WidgetReadingContent(
            kindRaw: "bloodPressure", title: "Blutdruck", symbol: "heart", value: "128/82", unit: "mmHg", taken: "gestern 19:40"
        )
        #expect(reading.spoken.text(isHidden: false) == "Blutdruck: 128/82 mmHg, gestern 19:40")
        #expect(reading.spoken.text(isHidden: true) == "Blutdruck")

        let dose = WidgetDoseContent.open(
            title: "Nächste Dosis", symbol: "pills.fill", time: "20:00", name: "Lisinopril", dose: "5 mg", detail: "2 von 3 genommen"
        )
        #expect(dose.spoken.text(isHidden: false) == "Nächste Dosis: Lisinopril, 5 mg, 20:00, 2 von 3 genommen")
        #expect(dose.spoken.text(isHidden: true) == "Nächste Dosis")
    }

    @Test("The one-line dose starts with the time, so only the name can be cut")
    func inlineDose() {
        let dose = WidgetDoseContent.open(title: "x", symbol: "pills.fill", time: "20:00", name: "Levothyroxin-Natrium")
        #expect(dose.inline == "20:00 Levothyroxin-Natrium")
        #expect(WidgetDoseContent.message(title: "x", symbol: "y", text: "Alles erledigt").inline == "Alles erledigt")
    }

    @Test("A day without a planned dose reads neither 0/0 nor complete")
    func nothingPlanned() {
        let ring = WidgetRingContent.doses(taken: 0, scheduled: 0, fraction: 0, isKnown: true, title: "x", spoken: nil)
        #expect(ring.value == WidgetRingContent.missing)
        #expect(ring.spoken.full == "x")
        let known = WidgetRingContent.doses(taken: 2, scheduled: 3, fraction: 2.0 / 3, isKnown: true, title: "x", spoken: nil)
        #expect(known.value == "2/3")
    }

    @Test("Unknown counts leave the ring empty")
    func unknownCounts() {
        let ring = WidgetRingContent.doses(taken: 3, scheduled: 3, fraction: 1, isKnown: false, title: "x", spoken: nil)
        #expect(ring.fraction == 0)
        #expect(ring.value == WidgetRingContent.missing)
        #expect(ring.symbol != "pills.fill")
    }

    @Test("Every band has a shape where colours are dropped", arguments: ["green", "yellow", "red"])
    func bandShape(band: String) {
        let ring = WidgetRingContent.score(70, band: band, title: "x", spoken: "70")
        #expect(ring.symbol == "heart.fill")
        #expect(ring.bandMark(tint: .fullColor) == nil)
        #expect(ring.bandMark(tint: .accented) == WidgetTintPolicy.healthScoreBandSymbol(band: band))
        #expect(ring.bandMark(tint: .vibrant) == ring.bandMark(tint: .accented))
    }

    @Test("A ring without a band has no shape for one")
    func noBandShape() {
        #expect(WidgetRingContent.score(70, band: nil, title: "x", spoken: "70").bandSymbol == nil)
        #expect(WidgetRingContent.score(nil, band: "green", title: "x", spoken: "").bandSymbol == nil)
    }

    @Test("A hidden score gives nothing away through its arc or its shape")
    func hiddenScore() {
        let good = WidgetRingContent.score(82, band: "green", title: "x", spoken: "82").hidden
        let low = WidgetRingContent.score(28, band: "red", title: "x", spoken: "28").hidden
        #expect(good.fraction == 0 && low.fraction == 0)
        #expect(good.tone == .neutral && low.tone == .neutral)
        #expect(good.bandMark(tint: .accented) == nil && low.bandMark(tint: .accented) == nil)
    }

    @Test("The value is offered in one order on both devices")
    func valueOrder() {
        let kinds = ["sleepDuration", "pulse", "bodyFat", "weight", "bloodPressure"]
        #expect(WidgetValueCatalog.ordered(kinds) { $0 } == ["bloodPressure", "weight", "pulse", "sleepDuration", "bodyFat"])
        for kind in WidgetValueCatalog.leadingKinds {
            #expect(MetricKind(rawValue: kind)?.isUnknown == false, "\(kind) is no kind of the app")
        }
    }

    /// The numbers differ, their digits do not: redacted, both pictures must be
    /// the same. An arc, a band colour or a value left open would differ.
    @Test("Redacted blocks look the same whatever they hide")
    @MainActor
    func redactedPicturesAreEqual() throws {
        func picture(_ view: some View, hidden: Bool) throws -> Data {
            let renderer = ImageRenderer(
                content: view.frame(width: 172, height: 76).environment(\.redactionReasons, hidden ? .privacy : [])
            )
            return try #require(renderer.uiImage?.pngData())
        }
        func ring(_ score: Int, _ band: String) -> WidgetSmallRing {
            WidgetSmallRing(content: .score(score, band: band, title: "x", spoken: ""), surface: .healthScore)
        }
        func reading(_ value: String) -> some View {
            WidgetReadingBlock(
                content: .init(kindRaw: "bloodPressure", title: "x", symbol: "heart", value: value, unit: "mmHg", taken: "19:40"),
                emptyText: "", form: .rectangular, surface: .latestMeasurement
            )
        }
        #expect(try picture(ring(82, "green"), hidden: true) == picture(ring(28, "red"), hidden: true))
        #expect(try picture(ring(82, "green"), hidden: false) != picture(ring(28, "red"), hidden: false))
        #expect(try picture(reading("128/82"), hidden: true) == picture(reading("182/28"), hidden: true))
        #expect(try picture(reading("128/82"), hidden: false) != picture(reading("182/28"), hidden: false))
    }
}
