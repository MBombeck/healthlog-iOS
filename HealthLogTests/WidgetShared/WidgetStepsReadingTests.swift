import Foundation
@testable import HealthLog
import Testing

/// "Latest measurement" without step samples, and the steps of the day as a
/// choice of their own (#378).
@Suite("Latest measurement widget: steps (#378)")
struct WidgetStepsReadingTests {
    private typealias Board = WidgetRingBoardTests

    private static func reading(_ kind: MetricKind, _ value: String) -> WidgetSnapshot.LatestMeasurement {
        .init(kindRaw: kind.rawValue, title: "t", formattedValue: value, unit: "", symbol: "s", recordedAt: Board.now)
    }

    private static func glance(_ kind: MetricKind) -> WidgetSnapshot.MetricGlance {
        .init(
            kindRaw: kind.rawValue, title: "t", symbol: "s", formattedValue: "128/82", unit: "mmHg", recordedAt: Board.yesterday,
            trend: [.init(date: Board.yesterday, value: 128)]
        )
    }

    @Test("Right after the update a stored step sample gives way to the newest reading")
    func storedStepSample() {
        let snapshot = Board.snapshot(latest: Self.reading(.steps, "12"), glances: [Self.glance(.bloodPressure)])
        #expect(WidgetMetricSelection.resolve(snapshot: snapshot, choice: nil).reading?.formattedValue == "128/82")
        let onlySteps = Board.snapshot(latest: Self.reading(.steps, "12"))
        #expect(WidgetMetricSelection.resolve(snapshot: onlySteps, choice: nil).reading == nil)
    }

    @Test("Steps today is the day's total with the last days behind it, and gone the next day")
    func stepsToday() {
        let trend: [WidgetSnapshot.MetricGlance.TrendPoint] = [
            .init(date: Board.yesterday, value: 7000), .init(date: Board.now, value: 4960)
        ]
        let snapshot = Board.snapshot(
            steps: WidgetStepsGlance(total: 4960, goal: nil, day: Board.now, readAt: Board.now, trend: trend)
        )
        let token = WidgetMetricSelection.stepsTodayToken
        let today = WidgetMetricSelection.resolve(snapshot: snapshot, choice: token, pickedTitle: "Steps today", now: Board.now)
        #expect(today.reading?.formattedValue == 4960.formatted() && today.reading?.title == "Steps today")
        #expect(today.reading?.kindRaw == MetricKind.steps.rawValue && !today.followsLatest)
        for family in [WidgetMetricSelection.TrendFamily.small, .medium, .large] {
            #expect(WidgetMetricSelection.drawsTrend(in: family, resolved: today))
        }
        let tomorrow = Board.now.addingTimeInterval(2 * 86400)
        #expect(WidgetMetricSelection.resolve(snapshot: snapshot, choice: token, now: tomorrow).reading == nil)
    }

    @Test("A snapshot of an older version decodes without rings and steps")
    func olderSnapshot() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let json = #"{"compliance":{"scheduled":1,"taken":1},"generatedAt":"2026-12-01T08:00:00Z"}"#
        let snapshot = try decoder.decode(WidgetSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.rings.isEmpty && snapshot.steps == nil)
    }
}
