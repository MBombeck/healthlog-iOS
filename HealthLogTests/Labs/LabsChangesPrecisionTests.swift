import Foundation
@testable import HealthLog
import Testing

/// The labs-changes card prints latest, delta and previous value with every
/// digit the server sent (bughunt #7): TSH 0.004 to 0.009 is not
/// "0.01, +0.01, previously 0".
@Suite("Labs changes card precision")
struct LabsChangesPrecisionTests {
    private let tsh = InsightsLabsChangesDTO.Change(
        analyte: "TSH",
        unit: "mIU/L",
        latest: 0.009,
        previous: 0.004,
        delta: 0.009 - 0.004,
        direction: "up",
        status: "below"
    )

    private func number(_ value: Double, decimals: Int) -> String {
        value.formatted(.number.precision(.fractionLength(decimals)))
    }

    @Test("The latest value keeps its third decimal")
    func latestKeepsDigits() {
        #expect(LabsChangesCard.valueLabel(tsh) == "\(number(0.009, decimals: 3)) mIU/L")
    }

    @Test("Delta and previous value are neither rounded up nor to zero")
    func deltaAndPreviousKeepDigits() {
        let line = LabsChangesCard.deltaLine(tsh)
        #expect(line.hasPrefix("↑ +\(number(0.005, decimals: 3)), "))
        #expect(line.hasSuffix(" \(number(0.004, decimals: 3))"))
    }

    @Test("A whole-number change prints without decimals")
    func wholeNumbers() {
        #expect(LabsChangesCard.format(42) == number(42, decimals: 0))
    }
}
