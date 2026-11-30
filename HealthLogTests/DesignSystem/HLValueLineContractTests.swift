@testable import HealthLog
import SwiftUI
import Testing

/// The value line (design contract web and iOS, 4.4): in a row group every
/// value ends on the same vertical line, whatever stands after it. The glyph
/// has a slot of one width at one distance from the value, and a row without
/// a glyph keeps the slot when its group has one.
@Suite("HLRowLayout: the values of a group end on one line")
@MainActor
struct HLValueLineContractTests {
    private static let width: CGFloat = 320
    private static let indicators: [HLRowIndicator] = [
        .disclosure, .expand(false), .expand(true),
        .symbol(HLRowIndicator.externalSymbol), .symbol("ellipsis"), .symbol("calendar"), .symbol("clock")
    ]

    /// Where the value (a marker block in the trailing slot) ends.
    private func valueEnd(indicator: HLRowIndicator, groupHasIndicator: Bool) throws -> CGFloat {
        let row = HLRowLayout(title: Text(verbatim: "Date"), indicator: indicator) {
            DesignContractMeasure.marker.frame(width: 40, height: 10)
        }
        .environment(\.hlRowGroupHasIndicator, groupHasIndicator)
        return try DesignContractMeasure.markerFrame(in: row, width: Self.width).frame.maxX
    }

    @Test("the value ends at the same place before every kind of glyph")
    func oneValueLine() throws {
        let expected = Self.width - HLRowMetrics.indicatorGap - HLRowMetrics.indicatorSlot
        for indicator in Self.indicators {
            let end = try valueEnd(indicator: indicator, groupHasIndicator: true)
            #expect(abs(end - expected) <= 1, "\(indicator): the value ends at \(end), the line is at \(expected)")
        }
    }

    @Test("a row without a glyph keeps the slot when its group has one, and the full width when it has none")
    func rowWithoutGlyph() throws {
        let line = Self.width - HLRowMetrics.indicatorGap - HLRowMetrics.indicatorSlot
        #expect(try abs(valueEnd(indicator: .hidden, groupHasIndicator: true) - line) <= 1)
        #expect(try abs(valueEnd(indicator: .hidden, groupHasIndicator: false) - Self.width) <= 1)
    }

    @Test("every glyph ends at the row's trailing edge", arguments: ["chevron.right", "arrow.up.right", "calendar", "clock"])
    func glyphAtTheEdge(symbol: String) throws {
        let row = HLRowLayout(
            title: Text(verbatim: "Date"),
            subtitle: nil,
            indicator: .symbol(symbol),
            configuration: .action(titleTint: HLText.primary, indicatorTint: DesignContractMeasure.marker),
            leading: { EmptyView() },
            trailing: { EmptyView() }
        )
        let frame = try DesignContractMeasure.markerFrame(in: row, width: Self.width).frame
        // SF Symbols keep a side bearing of up to 3 pt inside their frame.
        #expect(Self.width - frame.maxX <= 3, "\(symbol) ends at \(frame.maxX)")
        #expect(frame.minX >= Self.width - HLRowMetrics.indicatorSlot - 1, "\(symbol) stays inside its slot")
    }

    @Test("the inset of the value is one number for every glyph")
    func insetIsOneNumber() {
        let inset = HLRowMetrics.indicatorGap + HLRowMetrics.indicatorSlot
        for indicator in Self.indicators {
            #expect(HLRowMetrics.valueTrailingInset(indicator: indicator, groupHasIndicator: false) == inset)
        }
        #expect(HLRowMetrics.valueTrailingInset(indicator: .hidden, groupHasIndicator: true) == inset)
        #expect(HLRowMetrics.valueTrailingInset(indicator: .hidden, groupHasIndicator: false) == 0)
        #expect(HLRowMetrics.indicatorGap == HLSpace.sm)
    }

    @Test("a group has a glyph as soon as one of its rows has one")
    func groupCollectsItsRows() {
        var present = HLRowIndicatorPresenceKey.defaultValue
        HLRowIndicatorPresenceKey.reduce(value: &present) { false }
        #expect(!present)
        HLRowIndicatorPresenceKey.reduce(value: &present) { true }
        HLRowIndicatorPresenceKey.reduce(value: &present) { false }
        #expect(present)
    }

    @Test("every value of a group has one size and one weight, whatever it is")
    func oneValueFont() {
        #expect(HLRowValue.Emphasis.setting.font == HLRowValue.Emphasis.reading.font)
        #expect(HLValueSize.row.numberFont == HLRowValue.Emphasis.reading.font)
    }
}
