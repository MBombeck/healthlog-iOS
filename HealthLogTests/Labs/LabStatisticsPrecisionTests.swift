import Foundation
@testable import HealthLog
import Testing

/// Statistics over lab readings and the timeline's lab values keep enough
/// digits for small markers (bughunt #8): suppressed TSH at 0.004, 0.01 and
/// 0.02 never reads "Min 0, Ø 0, Max 0" or "0 mIU/L".
@Suite("Lab statistics precision")
struct LabStatisticsPrecisionTests {
    private static let english = Locale(identifier: "en_US")
    private static let german = Locale(identifier: "de_DE")

    private func number(_ value: Double, decimals: Int) -> String {
        value.formatted(.number.precision(.fractionLength(decimals)))
    }

    private func row(_ value: Double, printed: Double? = nil) -> LabResultDTO {
        LabResultDTO(
            id: UUID().uuidString, biomarkerId: nil, panel: nil, analyte: "TSH", value: value, unit: "mIU/L",
            referenceLow: 0.4, referenceHigh: 4, takenAt: "2026-11-05T08:00:00Z", source: "MANUAL",
            hasNote: false, rangeStatus: .below, createdAt: "2026-11-05T08:00:00Z",
            updatedAt: "2026-11-05T08:00:00Z", sourceValue: printed
        )
    }

    @Test("A statistic keeps its usual decimals and gains digits only when small")
    func statisticText() {
        #expect(RecordedNumber.statisticText(54.333, fractionDigits: 1, locale: Self.english) == "54.3")
        #expect(RecordedNumber.statisticText(123.46, fractionDigits: 1, locale: Self.english) == "123.5")
        #expect(RecordedNumber.statisticText(2, fractionDigits: 1, locale: Self.english) == "2")
        #expect(RecordedNumber.statisticText(0, fractionDigits: 1, locale: Self.english) == "0")
        #expect(RecordedNumber.statisticText(0.034 / 3, fractionDigits: 1, locale: Self.english) == "0.0113")
        #expect(RecordedNumber.statisticText(0.004, fractionDigits: 2, locale: Self.german) == "0,004")
        #expect(RecordedNumber.statisticText(-0.0065, fractionDigits: 1, locale: Self.english) == "-0.0065")
    }

    @Test("Min, mean, max and median of suppressed TSH are not zero")
    func biomarkerStatCells() throws {
        let rows = [row(0.004), row(0.01), row(0.02)]
        let stats = try #require(BiomarkerSeries.stats(for: rows))
        let cells = BiomarkerSeries.statCells(
            stats: stats,
            median: BiomarkerSeries.median(for: rows),
            unit: "mIU/L",
            rows: rows
        )
        #expect(cells.map(\.value) == [
            number(0.004, decimals: 3),
            number(0.0113, decimals: 4),
            number(0.02, decimals: 2),
            number(0.01, decimals: 2)
        ])
    }

    @Test("Min and max of converted readings follow the printed figure")
    func convertedReadings() throws {
        let rows = [row(5.172_097, printed: 200), row(6.206_517, printed: 240)]
        let stats = try #require(BiomarkerSeries.stats(for: rows))
        let cells = BiomarkerSeries.statCells(stats: stats, median: nil, unit: "mmol/L", rows: rows)
        #expect(cells.first?.value == number(5.17, decimals: 2))
        #expect(cells.last?.value == number(6.21, decimals: 2))
    }

    @Test("The timeline prints a small lab value with its digits")
    func timelineLabValue() {
        let wording = TimelineWording(read: nil, units: .standard)
        #expect(wording.value(0.004, key: "lab:tsh") == number(0.004, decimals: 3))
        #expect(wording.value(5.172, key: "lab:chol") == number(5.17, decimals: 2))
    }
}
