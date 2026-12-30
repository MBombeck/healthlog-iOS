import CoreGraphics
@testable import HealthLog
import SwiftUI
import Testing

/// One legend for every chart (#256): one key size, one text role, and
/// it wraps instead of cutting.
@MainActor
@Suite("Chart legend")
struct HLChartLegendTests {
    private static func legend(_ names: [String], arrangement: HLChartLegend.Arrangement = .flow) -> HLChartLegend {
        HLChartLegend(names.map { .init(.line(.gray), Text(verbatim: $0)) }, arrangement: arrangement)
    }

    @Test("the names stand in the chart's own text role, a row with a value in the roles of a fact row")
    func roles() {
        #expect(HLChartLegend.labelRole == .chartAxis)
        #expect(HLFactRow.labelRole == .rowTitle)
        #expect(HLFactRow.valueRole == .rowValue)
    }

    @Test("every kind of key takes the same square")
    func keySize() throws {
        let marks: [HLChartLegend.Mark] = [
            .line(.gray), .dashed(.gray), .area(.gray), .point(.gray), .drawn(Circle())
        ]
        for mark in marks {
            let size = try DesignContractMeasure.size(of: HLChartLegendKey(mark: mark), width: nil, typeSize: .large)
            #expect(size == CGSize(width: HLChartLegendKey.baseSide, height: HLChartLegendKey.baseSide))
        }
    }

    @Test("names that do not fit one line go to the next one")
    func wraps() throws {
        let short = try DesignContractMeasure.size(of: Self.legend(["Beginn"]).frame(width: 300), typeSize: .large)
        let long = try DesignContractMeasure.size(
            of: Self.legend(["Beginn", "Dosis geändert", "Pause", "Üblicher Bereich", "Ø vor dem Beginn"]).frame(width: 300),
            typeSize: .large
        )
        #expect(long.height > short.height * 1.5)
    }

    @Test("the cycle calendar keeps its two columns")
    func columns() throws {
        let two = try DesignContractMeasure.size(
            of: Self.legend(["Eins", "Zwei"], arrangement: .columns(2)).frame(width: 300), typeSize: .large
        )
        let one = try DesignContractMeasure.size(
            of: Self.legend(["Eins"], arrangement: .columns(2)).frame(width: 300), typeSize: .large
        )
        #expect(two.height == one.height)
        #expect(CycleCalendarLegend.columnCount == 2)
    }
}
