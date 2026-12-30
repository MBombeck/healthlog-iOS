import Foundation
@testable import HealthLog
import Testing

/// A value tick prints the number its line stands at. The labels were cut to
/// one decimal while the steps go down to a hundredth, so body temperature
/// read 36, 36.2, 36.5, 36.8, 37 over lines a quarter degree apart, and waist
/// to height read "0.5" seven times.
@Suite("Value axis labels say where the line stands")
struct ChartAxisLabelTests {
    @Test("No two ticks share a label, and every label is its tick", arguments: [
        (36.2, 37.1), (0.69, 0.74), (0.49, 0.53), (5.2, 6.1), (24.1, 25.0), (0.01, 0.09), (0.004, 0.009), (60.0, 140.0), (71.0, 75.0)
    ])
    func ticksReadBack(low: Double, high: Double) throws {
        let domain = MetricChartScale.yDomain(values: [low, high])
        let step = try #require(MetricChartScale.tickStep(for: domain))
        let ticks = Array(stride(from: domain.lowerBound, through: domain.upperBound + step / 2, by: step))
        #expect(ticks.count >= 3)
        let labels = ticks.map { HLChartAxis.valueLabel($0, label: nil) }
        #expect(Set(labels).count == labels.count, "\(labels)")
        let parser = FloatingPointFormatStyle<Double>.number.parseStrategy
        for (tick, label) in zip(ticks, labels) {
            #expect(try abs(parser.parse(label) - tick) < 1e-6, "\(label) at \(tick)")
        }
    }
}
