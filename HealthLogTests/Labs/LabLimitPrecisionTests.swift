import Foundation
@testable import HealthLog
import Testing

/// A reference bound, a chart point and a lab reading print the same digits.
/// The bounds were cut to two decimals beside a reading that kept all of its
/// own, so troponin 0.013 stood next to "≤ 0.01" and read as raised.
@Suite("Lab bounds and chart values keep their digits")
struct LabLimitPrecisionTests {
    private func number(_ value: Double, decimals: Int) -> String {
        value.formatted(.number.precision(.fractionLength(decimals)))
    }

    private func point(_ value: Double, printed: Double? = nil) -> BiomarkerChart.DatedValue {
        BiomarkerChart.DatedValue(id: "p", date: .now, value: value, printed: printed)
    }

    @Test("A small bound is neither cut nor zero", arguments: [(0.014, 3), (0.005, 3), (0.004, 3), (0.27, 2), (4.5, 1), (140, 0)])
    func boundsKeepDigits(bound: Double, decimals: Int) throws {
        let text = number(bound, decimals: decimals)
        #expect(BiomarkerSeries.referenceText(low: nil, high: bound, unit: "ng/mL") == "≤ \(text) ng/mL")
        #expect(BiomarkerSeries.referenceText(low: bound, high: nil, unit: "ng/mL") == "≥ \(text) ng/mL")
        #expect(try #require(LabResultDetailScreen.rangeText(low: nil, high: bound, unit: "ng/mL")).contains(text))
        #expect(LabRangeBar.number(bound) == text)
    }

    @Test("A reading inside its range never prints above the bound")
    func readingAndBoundInOrder() throws {
        let locale = Locale(identifier: "en_US")
        let reading = try #require(Double(RecordedNumber.text(0.013, locale: locale)))
        let bound = try #require(Double(RecordedNumber.limitText(0.014, locale: locale)))
        #expect(reading < bound)
    }

    @Test("A bound the server converted reads like a figure, not like its division")
    func convertedBound() {
        // 200 mg/dL of cholesterol in mmol/L, and 5.7 % in mmol/mol.
        #expect(RecordedNumber.limitText(200 / 38.67) == number(5.17, decimals: 2))
        #expect(RecordedNumber.limitText(38.79781420765) == number(38.8, decimals: 1))
        // Binary noise is no digit.
        #expect(RecordedNumber.limitText(0.1 + 0.2) == number(0.3, decimals: 1))
        #expect(RecordedNumber.limitText(150_000) == number(150_000, decimals: 0))
    }

    @Test("The scrubbed point reads like the head of the page")
    func chartPoint() {
        #expect(BiomarkerChart.valueText(point(0.004), fractionDigits: nil) == number(0.004, decimals: 3))
        #expect(BiomarkerChart.valueText(point(5.1719679, printed: 200), fractionDigits: nil) == RecordedNumber.text(
            5.1719679,
            printed: 200
        ))
        #expect(BiomarkerChart.spokenValue(0.004, unit: "1") == number(0.004, decimals: 3))
        // A metric the person defined keeps the decimals they set.
        #expect(BiomarkerChart.valueText(point(7.126), fractionDigits: 3 ... 3) == number(7.126, decimals: 3))
        #expect(CustomMetricSeries.statisticFractionDigits(decimals: 3) == 0 ... 3)
        #expect(CustomMetricSeries.statisticFractionDigits(decimals: 0) == 0 ... 1)
    }

    /// A notification said "troponin 0 ng/mL is above your range (≤ 0)".
    @Test("The out-of-range notification prints the reading and its bound with their digits", arguments: [
        nudgeRow(value: 0.02, high: 0.014),
        nudgeRow(value: 0.014, high: 0.013),
        nudgeRow(value: 4.24, high: 4.2),
        nudgeRow(value: 5.1719679, printed: 200, high: 5.0)
    ])
    func notificationKeepsDigits(row: LabResultDTO) throws {
        let body = ThresholdNudgeContent(lab: row).body
        let reading = try RecordedNumber.text(#require(row.value), printed: row.sourceValue)
        let bound = try RecordedNumber.limitText(#require(row.referenceHigh))
        #expect(body.contains("\(reading) ng/mL"))
        #expect(body.contains(String(localized: "threshold.nudge.range.atMost \(bound)")))
        #expect(reading != bound)
    }

    @Test("Troponin 0.02 over 0.014 names both numbers in the notification")
    func notificationNamesSmallNumbers() {
        let body = ThresholdNudgeContent(lab: Self.nudgeRow(value: 0.02, high: 0.014)).body
        #expect(body.contains(number(0.02, decimals: 2)))
        #expect(body.contains(number(0.014, decimals: 3)))
        #expect(ThresholdNudgeContent.formatRange(low: 0.27, high: 4.25)
            == HLNumberFormat.range(number(0.27, decimals: 2), number(4.25, decimals: 2)))
    }

    /// The review field of a scanned report is what gets saved: four fixed
    /// decimals turned 0.00004 into 0.
    @Test("A scanned number reaches the review field with every digit", arguments: [0.00004, 0.014, 4.24, 1234.5678, 140])
    func scannedNumberKeepsDigits(value: Double) {
        let field = LabScanRow.editableNumber(value)
        #expect(field == RecordedNumber.entryText(value))
        #expect(LocaleDecimalParser.parse(field) == value)
    }

    private static func nudgeRow(value: Double, printed: Double? = nil, high: Double) -> LabResultDTO {
        LabResultDTO(
            id: "nudge",
            biomarkerId: nil,
            panel: nil,
            analyte: "Troponin",
            value: value,
            unit: "ng/mL",
            referenceLow: nil,
            referenceHigh: high,
            takenAt: "2026-11-01T08:00:00Z",
            source: "MANUAL",
            hasNote: false,
            rangeStatus: .above,
            createdAt: "2026-11-01T08:00:00Z",
            updatedAt: "2026-11-01T08:00:00Z",
            sourceValue: printed
        )
    }

    @Test("VoiceOver names the bound line with its digits")
    @MainActor
    func spokenBoundLine() throws {
        let band = HLChartReferenceLines.band(lower: nil, upper: 0.014, unit: "ng/mL")
        let line = try #require(band.lines.first)
        #expect(HLReferenceLineStyle(line: line).accessibilityValue(unit: "ng/mL").hasPrefix(number(0.014, decimals: 3)))
    }
}
