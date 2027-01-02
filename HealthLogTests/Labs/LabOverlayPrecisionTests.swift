import Foundation
@testable import HealthLog
import Testing

/// The lab overlay on a metric page prints a reading as the lab page does
/// (bughunt #6): the printed figure sets the significant digits of a
/// converted value, and a stored value keeps every digit.
@Suite("Lab overlay value precision")
struct LabOverlayPrecisionTests {
    private func point(_ value: Double, printed: Double? = nil) -> TimelineLabPoint {
        TimelineLabPoint(id: "p", date: "2026-11-05", value: value, sourceValue: printed, rangeStatus: .inRange)
    }

    private func number(_ value: Double, decimals: Int) -> String {
        value.formatted(.number.precision(.fractionLength(decimals)))
    }

    @Test("A value converted from 200 mg/dL keeps three significant digits")
    func convertedFromPrintedInteger() {
        let text = ChartLabOverlay.valueText(point(5.17, printed: 200), unit: "mmol/L")
        #expect(text == "\(number(5.17, decimals: 2)) mmol/L")
    }

    @Test("A stored small reading without a printed figure is not shown as zero")
    func storedSmallReading() {
        let text = ChartLabOverlay.valueText(point(0.004), unit: "mIU/L")
        #expect(text == "\(number(0.004, decimals: 3)) mIU/L")
    }

    @Test("VoiceOver reads the same digits")
    func spokenKeepsDigits() {
        let spoken = ChartLabOverlay.spokenValue(point(5.17, printed: 200), unit: "mmol/L")
        #expect(spoken.hasPrefix("\(number(5.17, decimals: 2)) mmol/L"))
    }
}
