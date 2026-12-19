@testable import HealthLog
import SwiftUI
import Testing

/// A fact row with a long value (HealthLog#2057): the practice of a
/// vaccination squeezed its label "Praxis oder Arzt" into a column of single
/// letters. The label keeps the width of its words; the value wraps beside it
/// or moves under it, and the row grows in height instead.
@MainActor
@Suite("HLFactRow with long values")
struct HLFactRowLayoutTests {
    private static let label = "Praxis oder Arzt"
    private static let shortValue = "Dr. Brandt"
    private static let longValue =
        "Gemeinschaftspraxis für Allgemeinmedizin Dr. med. Hans-Joachim Brandt-Lindemann und Kollegen"

    /// The row with its label in the marker colour, to find the label again
    /// in the picture.
    private func row(value: String) -> some View {
        HLFactRow(
            label: Text(verbatim: Self.label).foregroundColor(DesignContractMeasure.marker),
            value: Text(verbatim: value)
        )
    }

    /// The label alone, on one line.
    private func labelLine(typeSize: DynamicTypeSize) throws -> CGSize {
        try DesignContractMeasure.size(
            of: Text(verbatim: Self.label).font(HLTextRole.rowTitle.font),
            width: nil,
            typeSize: typeSize
        )
    }

    // MARK: - Arrangement

    @Test("a value that fits stays on the label's line")
    func shortValueBeside() {
        let arrangement = HLFactRowLayout.arrangement(available: 320, labelWidth: 120, valueWidth: 80) { _ in 1 }
        #expect(arrangement == .beside)
    }

    @Test("a value a little too long wraps beside the label")
    func mediumValueWrapsBeside() {
        let arrangement = HLFactRowLayout.arrangement(available: 320, labelWidth: 80, valueWidth: 260) { _ in 2 }
        #expect(arrangement == .besideWrapped)
    }

    @Test("a value that needs more than two lines beside the label moves under it")
    func longValueStacks() {
        let arrangement = HLFactRowLayout.arrangement(available: 320, labelWidth: 120, valueWidth: 700) { _ in 4 }
        #expect(arrangement == .stacked)
    }

    @Test("a label that leaves too little room for the value puts the value under it")
    func wideLabelStacks() {
        let arrangement = HLFactRowLayout.arrangement(available: 320, labelWidth: 220, valueWidth: 140) { _ in 1 }
        #expect(arrangement == .stacked)
    }

    // MARK: - Measured

    @Test("a short value keeps the row one line high", arguments: [DynamicTypeSize.large, .xxxLarge])
    func shortValueOneLine(typeSize: DynamicTypeSize) throws {
        let size = try DesignContractMeasure.size(of: row(value: Self.shortValue), typeSize: typeSize)
        let line = try labelLine(typeSize: typeSize)
        #expect(size.height < line.height * 1.5, "a short value broke the row into two lines")
    }

    @Test(
        "a long value leaves the label in one piece and the row grows",
        arguments: [DynamicTypeSize.large, .xxxLarge, .accessibility1]
    )
    func longValueKeepsLabel(typeSize: DynamicTypeSize) throws {
        let line = try labelLine(typeSize: typeSize)
        let found = try DesignContractMeasure.markerFrame(in: row(value: Self.longValue), typeSize: typeSize)

        // The label stands on one line in its full width, not in a column of letters.
        #expect(found.frame.height < line.height * 1.3, "the label broke over several lines")
        #expect(found.frame.width > line.width * 0.85, "the label was squeezed narrower than its words")

        // The value wraps, so the row is taller than one line.
        #expect(found.size.height > line.height * 1.8, "the long value did not wrap")
        // A squeezed label (one letter per line) would make the row many times taller.
        #expect(found.size.height < line.height * 8, "the row grew far beyond the value's lines")
    }

    @Test("a long value is no taller than its lines across the row under the label")
    func longValueStacksUnderLabel() throws {
        let size = try DesignContractMeasure.size(of: row(value: Self.longValue))
        let label = try labelLine(typeSize: .large)
        let value = try DesignContractMeasure.size(
            of: Text(verbatim: Self.longValue).font(HLTextRole.rowValue.font),
            width: 320
        )
        #expect(abs(size.height - (label.height + HLFactRowLayout.stackedSpacing + value.height)) <= 1)
    }

    @Test("a detail line stands under the value and the row grows by it")
    func detailLine() throws {
        #expect(HLFactRow.detailRole == .rowSubtitle)
        let plain = try DesignContractMeasure.size(of: HLFactRow(label: Text(verbatim: "Arzt"), value: Text(verbatim: "Dr. Brandt")))
        let detailed = try DesignContractMeasure.size(of: HLFactRow(
            label: Text(verbatim: "Arzt"),
            value: Text(verbatim: "Dr. Brandt"),
            detail: Text(verbatim: "Hausarztpraxis Lindenstraße")
        ))
        #expect(detailed.height > plain.height * 1.6, "the detail line is missing under the value")
    }
}
