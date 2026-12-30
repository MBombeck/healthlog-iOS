import Foundation
@testable import HealthLog
import Testing

/// #341: what stands beside the list of readings on a wide window.
@Suite("Measurement list pane")
struct MeasurementListPaneTests {
    private func reading(_ id: String, kind: MetricKind = .weight) -> HealthLog.Measurement {
        HealthLog.Measurement(id: id, kind: kind, recordedAt: Date(timeIntervalSince1970: 1_800_000_000), value: .scalar(1))
    }

    @Test("The selected reading stands there, the trend alone without one")
    func selectedOrTrend() {
        let rows = [reading("a"), reading("b")]
        #expect(MeasurementListPaneRule.reading(selected: "b", in: rows, kind: .weight)?.id == "b")
        #expect(MeasurementListPaneRule.reading(selected: nil, in: rows, kind: .weight) == nil)
    }

    @Test("A deleted or filtered away reading gives the pane back to the trend")
    func goneReading() {
        #expect(MeasurementListPaneRule.reading(selected: "gone", in: [reading("a")], kind: .weight) == nil)
        #expect(MeasurementListPaneRule.reading(selected: "a", in: [], kind: .weight) == nil)
    }

    @Test("A metric without a trend shows its first reading", arguments: [
        MetricKind.irregularRhythmNotification, .audioExposureEvent, .unknown, .mood
    ])
    func withoutTrend(kind: MetricKind) {
        let rows = [reading("a", kind: kind), reading("b", kind: kind)]
        #expect(!MeasurementListPaneRule.drawsTrend(kind))
        #expect(MeasurementListPaneRule.reading(selected: nil, in: rows, kind: kind)?.id == "a")
        #expect(MeasurementListPaneRule.reading(selected: "b", in: rows, kind: kind)?.id == "b")
        #expect(MeasurementListPaneRule.reading(selected: nil, in: [], kind: kind) == nil)
    }

    @Test("Measured metrics draw a trend", arguments: [MetricKind.weight, .bloodPressure, .glucose, .sleep, .steps, .bmi])
    func withTrend(kind: MetricKind) {
        #expect(MeasurementListPaneRule.drawsTrend(kind))
    }

    @Test("A second tap on the selected row clears the selection")
    func tapTwice() {
        #expect(MeasurementListPaneRule.selection(afterTapOn: "a", current: nil) == "a")
        #expect(MeasurementListPaneRule.selection(afterTapOn: "b", current: "a") == "b")
        #expect(MeasurementListPaneRule.selection(afterTapOn: "a", current: "a") == nil)
    }
}
