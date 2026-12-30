import Foundation
@testable import HealthLog
import SwiftUI
import Testing

/// The one card of the latest reading (#266): the roles of the blood
/// pressure page, the same card on every page, one form of the date.
@MainActor
@Suite("Reading hero")
struct HLReadingHeroTests {
    @Test("number, unit and date take the reference page's roles")
    func roles() {
        #expect(HLReadingHeroStyle.numberRole == .heroValue)
        #expect(HLReadingHeroStyle.unitRole == .valueUnit)
        #expect(HLReadingHeroStyle.dateRole == .rowSubtitle)
    }

    @Test("the lab hero is the metric page's card: the same height with the same lines", arguments: [
        DynamicTypeSize.large, .xxxLarge
    ])
    func oneHeight(typeSize: DynamicTypeSize) throws {
        let date = Text(verbatim: "Mittwoch, 23. Dezember 08:12")
        let reference = try DesignContractMeasure.size(
            of: HLReadingHero(number: "128/82", unit: "mmHg", date: date), typeSize: typeSize
        )
        let lab = try DesignContractMeasure.size(
            of: LabReadingHero(
                reading: .init(value: 2.1, valueText: nil, unit: "mg/L", printed: nil),
                status: .unknown,
                caption: "Mittwoch, 23. Dezember 08:12",
                conversion: LabConversion(converted: nil, sourceValue: nil, sourceUnit: nil, printedReferenceText: nil)
            ),
            typeSize: typeSize
        )
        #expect(lab.height == reference.height)
    }

    @Test("without a number the card says so and drops the unit")
    func missingNumber() throws {
        let empty = try DesignContractMeasure.size(of: HLReadingHero(number: nil, unit: "mg"), typeSize: .large)
        let filled = try DesignContractMeasure.size(of: HLReadingHero(number: "12", unit: "mg"), typeSize: .large)
        #expect(empty.height == filled.height)
    }

    /// Settings of their own, so no test reads or changes another's choice.
    private func defaults(time: HLTimeFormat, date: HLDateFormat = .monthDayYear) throws -> UserDefaults {
        let defaults = try #require(UserDefaults(suiteName: "hero.\(UUID().uuidString)"))
        defaults.set(time.rawValue, forKey: HLTimeFormat.defaultsKey)
        defaults.set(date.rawValue, forKey: HLDateFormat.defaultsKey)
        return defaults
    }

    @Test("the date line follows the chosen clock and order, as the rows under the card do")
    func followsTheSettings() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let date = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 14, minute: 5)))
        func text(_ time: HLTimeFormat) throws -> String {
            try HLReadingHeroStyle.dateText(for: date, now: date, calendar: calendar, defaults: defaults(time: time))
        }
        #expect(try text(.twentyFourHour).contains("14:05"))
        #expect(try text(.twelveHour).contains("2:05"))
        #expect(try !text(.twelveHour).contains("14"))
    }

    @Test("an own metric's hero shows the time its row shows")
    func ownMetricFollowsTheSettings() throws {
        let entry = CustomMetricEntryDTO(
            id: "e1", customMetricId: "m1", value: 4, unit: "x", measuredAt: "2026-11-30T14:05:00.000Z"
        )
        let instant = try #require(LabsDateFormat.parse(entry.measuredAt))
        for time in [HLTimeFormat.twelveHour, .twentyFourHour] {
            let defaults = try defaults(time: time)
            let line = CustomMetricDetailScreen.dateText(entry, defaults: defaults)
            let row = HLDateFormat.dateTime(instant, defaults: defaults)
            let digits = { (text: String) in
                text.components(separatedBy: CharacterSet(charactersIn: "0123456789:").inverted).last { $0.contains(":") }
            }
            #expect(digits(line) == digits(row), "\(line) and \(row)")
        }
    }

    @Test("a nutrient's day has a weekday and no time")
    func wholeDay() throws {
        let now = try #require(CalendarDate.localDay("2026-12-23"))
        let line = try NutrientDetailScreen.dateText("2026-12-22", now: now, defaults: defaults(time: .twentyFourHour))
        #expect(line.contains("22"))
        #expect(!line.contains(":"))
        #expect(!line.contains("2026"))
        #expect(NutrientDetailScreen.dateText("unknown") == "unknown")
    }

    @Test("VoiceOver reads number and unit in one go")
    func spoken() {
        #expect(HLReadingHeroStyle.spoken(number: "+120", unit: "kcal") == "+120 kcal")
        #expect(HLReadingHeroStyle.spoken(number: "7 h", unit: nil) == "7 h")
        #expect(HLReadingHeroStyle.spoken(number: "7 h", unit: "") == "7 h")
        #expect(HLReadingHeroStyle.spoken(number: nil, unit: "mg") == nil)
    }

    @Test("a reading of this year keeps its day, one of another year names it")
    func year() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 12)))
        let recent = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 4, hour: 8)))
        let old = try #require(calendar.date(from: DateComponents(year: 2024, month: 3, day: 4, hour: 8)))
        #expect(!HLReadingHeroStyle.dateText(for: recent, now: now, calendar: calendar).contains("2026"))
        #expect(HLReadingHeroStyle.dateText(for: old, now: now, calendar: calendar).contains("2024"))
    }

    @Test("the energy balance is a figure and its unit, the row keeps both together")
    func energyFigure() {
        #expect(EnergyBalanceFormat.signedKcal(120) == "\(EnergyBalanceFormat.signedNumber(120)) \(EnergyBalanceFormat.unit)")
    }
}
