import Foundation
@testable import HealthLog
import Testing

private typealias Measurement = HealthLog.Measurement

/// **#366 (F11) — "last recorded" is a reading, not a step sample, and a
/// blood pressure keeps its place before its own pulse.** One rule for the
/// watch face and the phone widget.
@Suite("Latest reading rule (#366)")
struct LatestReadingRuleTests {
    private static let now = Date(timeIntervalSince1970: 1_798_000_000)

    private static func row(_ kind: MetricKind, _ value: Double, secondsAgo: TimeInterval) -> Measurement {
        Measurement(
            id: "\(kind.rawValue)-\(secondsAgo)", kind: kind, recordedAt: now.addingTimeInterval(-secondsAgo),
            value: kind == .bloodPressure ? .bloodPressure(systolic: value, diastolic: 80) : .scalar(value)
        )
    }

    private static func latest(_ rows: [Measurement]) -> MetricKind? {
        Measurement.latestNamedReading(in: rows)?.kind
    }

    @Test("a day total never counts, however new")
    func dayTotalsAreSkipped() {
        for total in MetricKind.allCases where total.isCumulative {
            #expect(Self.latest([Self.row(total, 12, secondsAgo: 1), Self.row(.weight, 72, secondsAgo: 9000)]) == .weight)
        }
        #expect(Self.latest([Self.row(.steps, 12, secondsAgo: 1)]) == nil)
    }

    @Test("a blood pressure wins over its own pulse, in either order")
    func bloodPressureBeforeItsPulse() {
        let pressure = Self.row(.bloodPressure, 128, secondsAgo: 60)
        let pulse = Self.row(.pulse, 64, secondsAgo: 60)
        #expect(Self.latest([pressure, pulse]) == .bloodPressure)
        #expect(Self.latest([pulse, pressure]) == .bloodPressure)
    }

    @Test("a later pulse of its own is the latest reading")
    func laterPulseCounts() {
        #expect(Self.latest([Self.row(.bloodPressure, 128, secondsAgo: 600), Self.row(.pulse, 64, secondsAgo: 5)]) == .pulse)
    }

    @MainActor
    @Test("a page of step samples alone keeps the reading the widget had")
    func fullStepPageKeepsTheReading() async {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("latest-rule-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = WidgetSnapshotStore(url: url)
        let writer = WidgetSnapshotWriter(store: store, reloader: WidgetTimelineReloader(reload: { _ in }, reloadAll: {}))
        let weight = [Self.row(.weight, 72, secondsAgo: 90000)]
        writer.refreshLatestMeasurement(
            .make(from: weight[0]), glances: WidgetSnapshot.MetricGlance.makeAll(from: weight), pageMayBeTruncated: false
        )
        writer.refreshLatestMeasurement(nil, glances: [], pageMayBeTruncated: true)
        await writer.drainPendingWrites()
        #expect(store.read()?.latestMeasurement?.kindRaw == MetricKind.weight.rawValue)

        // A complete page without readings is the truth: there are none left.
        writer.refreshLatestMeasurement(nil, glances: [], pageMayBeTruncated: false)
        await writer.drainPendingWrites()
        #expect(store.read()?.latestMeasurement == nil)
    }
}
