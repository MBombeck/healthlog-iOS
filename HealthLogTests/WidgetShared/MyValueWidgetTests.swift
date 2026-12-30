import Foundation
@testable import HealthLog
import Testing

/// **"My value" on the iPhone (#369).** A widget that was placed before
/// keeps what it showed, and a picked value that is missing says so instead of
/// turning into another one.
@MainActor
@Suite("My value widget (#369)")
struct MyValueWidgetTests {
    private static let now = Date(timeIntervalSince1970: 1_798_030_800)
    private static let day: TimeInterval = 86400
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .gmt
        return calendar
    }()

    private static func glance(_ id: String, _ value: String = "1", trend: [Double] = []) -> WidgetSnapshot.MetricGlance {
        .init(
            kindRaw: id, title: id, symbol: "heart", formattedValue: value, unit: "u", recordedAt: now,
            trend: trend.enumerated().map { index, value in
                .init(date: now.addingTimeInterval(Double(index - trend.count) * day), value: value)
            }
        )
    }

    private static func snapshot(
        latest: WidgetSnapshot.LatestMeasurement? = nil,
        metrics: [WidgetSnapshot.MetricGlance] = [],
        personal: [WidgetSnapshot.MetricGlance] = []
    ) -> WidgetSnapshot {
        WidgetSnapshot(
            nextDose: nil, compliance: .init(scheduled: 0, taken: 0), latestMeasurement: latest, metricGlances: metrics,
            personalGlances: personal, generatedAt: now
        )
    }

    // MARK: The choice

    @Test("An own metric and the mood show themselves, and nothing else when they are missing")
    func personalChoices() {
        let own = WidgetValueChoice.own("m1")
        let snapshot = Self.snapshot(
            latest: Self.glance("weight", "72").latest,
            metrics: [Self.glance("weight", "72")],
            personal: [Self.glance(own, "31", trend: [29, 30, 31]), Self.glance(WidgetValueChoice.mood, "4")]
        )
        let shown = WidgetMetricSelection.resolve(snapshot: snapshot, choice: own)
        #expect(shown.reading?.formattedValue == "31")
        #expect(shown.trend.count == 3)
        #expect(WidgetMetricSelection.resolve(snapshot: snapshot, choice: WidgetValueChoice.mood).reading?.formattedValue == "4")

        for missing in [WidgetValueChoice.own("gone"), "pulse", "a kind of a later version"] {
            #expect(WidgetMetricSelection.resolve(snapshot: snapshot, choice: missing).reading == nil, "\(missing)")
        }
    }

    @Test("A personal value is never the last reading of a widget without a choice")
    func latestStaysTheServersOwn() {
        let snapshot = Self.snapshot(personal: [Self.glance(WidgetValueChoice.own("m1"), "31")])
        #expect(WidgetMetricSelection.resolve(snapshot: snapshot, choice: nil).reading == nil)
        #expect(snapshot.metricGlances.latestReading == nil)
    }

    @Test("A snapshot of the build before decodes without personal values")
    func olderSnapshot() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let latest = Self.glance("weight", "72").latest
        var object = try #require(
            JSONSerialization.jsonObject(with: encoder.encode(Self.snapshot(latest: latest))) as? [String: Any]
        )
        object["personalGlances"] = nil
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(WidgetSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.personalGlances.isEmpty)
        #expect(WidgetMetricSelection.resolve(snapshot: decoded, choice: nil).reading == latest)
    }

    // MARK: The look

    @Test("Value only draws no line anywhere, with trend draws it for the last reading too")
    func looks() {
        let snapshot = Self.snapshot(
            latest: Self.glance("weight").latest, metrics: [Self.glance("weight", trend: [1, 2, 3])]
        )
        let latest = WidgetMetricSelection.resolve(snapshot: snapshot, choice: nil)
        let picked = WidgetMetricSelection.resolve(snapshot: snapshot, choice: "weight")
        typealias Family = WidgetMetricSelection.TrendFamily
        for family in [Family.small, .medium, .large, .extraLarge, .accessoryRectangular] {
            #expect(!WidgetMetricSelection.drawsTrend(in: family, resolved: picked, look: .valueOnly), "\(family)")
            #expect(WidgetMetricSelection.drawsTrend(in: family, resolved: latest, look: .withTrend), "\(family)")
        }
        // Without the setting the small sizes keep the look they had.
        #expect(!WidgetMetricSelection.drawsTrend(in: .small, resolved: latest))
        #expect(!WidgetMetricSelection.drawsTrend(in: .accessoryRectangular, resolved: latest))
        #expect(!WidgetMetricSelection.drawsTrend(in: .accessoryCircular, resolved: picked, look: .withTrend))
        let bare = WidgetMetricSelection.resolve(snapshot: Self.snapshot(metrics: [Self.glance("weight")]), choice: "weight")
        #expect(!WidgetMetricSelection.drawsTrend(in: .small, resolved: bare, look: .withTrend), "no days, no line")
    }

    // MARK: The list

    @Test("The list has one order: the four people track first, then sleep and mood, then their own")
    func listOrder() {
        let own = WidgetValueChoice.own("m1")
        let ids = ["sleep", "bodyFat", "pulse", "weight", own, WidgetValueChoice.mood, "bloodPressure"]
        let groups = WidgetValueChoice.grouped(ids) { $0 }
        #expect(groups.map(\.group) == [.body, .restAndMood, .own])
        #expect(groups.map(\.items) == [["bloodPressure", "weight", "pulse", "bodyFat"], ["sleep", WidgetValueChoice.mood], [own]])
        #expect(WidgetValueChoice.grouped([String]()) { $0 }.isEmpty)
    }

    @Test("The modules of the choices are the ones of the app's own map")
    func moduleParity() {
        #expect(MetricKind.mood.rawValue == WidgetValueChoice.mood)
        for module in ModuleKey.allCases {
            let kinds = Set(module.dashboardMetricKinds.map(\.rawValue))
            #expect(WidgetValueChoice.moduleKinds[module.wireKey] ?? [] == kinds, "\(module)")
        }
        #expect(WidgetValueChoice.module(of: "weight") == nil)
    }

    // MARK: The tap

    @Test("A tap leads to the value or into its form, never into the form of another kind")
    func links() {
        func link(_ choice: String?, _ tap: WidgetValueTap, shown: String? = nil) -> String? {
            WidgetValueLink.url(choice: choice, shown: shown, tap: tap)?.absoluteString
        }
        #expect(link("weight", .log) == "healthlog://capture/weight")
        #expect(link(nil, .log, shown: "weight") == "healthlog://capture")
        #expect(link(WidgetValueChoice.mood, .log) == "healthlog://mood")
        #expect(link(WidgetValueChoice.own("m1"), .log) == "healthlog://own-metric/m1/log")
        #expect(link(WidgetValueChoice.own("m1"), .view) == "healthlog://own-metric/m1")
        // As before the settings: the page of the reading on display.
        #expect(link(nil, .view, shown: "weight") == InsightsLatestMeasurementDeepLink.url(forKindRaw: "weight")?.absoluteString)
        // Sleep cannot be typed in, so its page opens.
        #expect(link("sleep", .log) == InsightsLatestMeasurementDeepLink.url(forKindRaw: "sleep")?.absoluteString)
        let steps = InsightsLatestMeasurementDeepLink.url(forKindRaw: "steps")?.absoluteString
        #expect(link(WidgetMetricSelection.stepsTodayToken, .log) == steps)
    }

    @Test("Every kind a tap may record is one the app can write by hand")
    func loggableKindsAreWritable() {
        for kind in WidgetValueLink.loggableKinds {
            let value: MeasurementValue = kind == .bloodPressure ? .bloodPressure(systolic: 120, diastolic: 80) : .scalar(1)
            let row = HealthLog.Measurement(id: "x", kind: kind, recordedAt: Self.now, value: value)
            #expect(!row.toCreateDTOs().isEmpty, "\(kind)")
        }
    }

    @Test("The app reads the widget's links, and nothing tampered with")
    func routes() throws {
        func route(_ string: String) throws -> DeepLinkRoute? {
            try DeepLinkRoute(url: #require(URL(string: string)))
        }
        for kind in WidgetValueLink.loggableKinds {
            #expect(try route("healthlog://capture/\(kind.rawValue)") == .captureKind(kind))
        }
        #expect(try route("healthlog://capture") == .capture)
        #expect(try route("healthlog://capture/steps") == .capture, "a kind without a form opens the choice")
        #expect(try route("healthlog://own-metric/cm_1") == .ownMetric(id: "cm_1", logs: false))
        #expect(try route("healthlog://own-metric/cm_1/log") == .ownMetric(id: "cm_1", logs: true))
        let tampered = try #require(URL(string: "healthlog://own-metric/a%20b"))
        #expect(DeepLinkRoute(url: tampered) == .unknown(tampered))
    }

    @Test("The router opens the form with its kind, and an own metric on the measurements")
    func routing() {
        let router = AppRouter()
        router.apply(.captureKind(.weight), isAuthenticated: true)
        #expect(router.consumeShellRequests() == [.measurePrefill(.weight)])
        router.apply(.ownMetric(id: "cm_1", logs: true), isAuthenticated: true)
        #expect(router.selectedTab == .more)
        #expect(router.morePath.count == 2)
    }

    // MARK: The own metrics

    private static func metric(
        _ id: String, value: Double?, unit: String = "kg", daysAgo: Double = 0
    ) -> CustomMetricDTO {
        CustomMetricDTO(
            id: id, name: "Name \(id)", unit: unit, decimals: 1,
            latest: value.map { .init(value: $0, unit: unit, measuredAt: stamp(daysAgo)) }, entryCount: value == nil ? 0 : 1
        )
    }

    private static func stamp(_ daysAgo: Double) -> String {
        ISO8601DateFormatter().string(from: now.addingTimeInterval(-daysAgo * day))
    }

    private static func entry(_ value: Double, unit: String = "kg", daysAgo: Double) -> CustomMetricEntryDTO {
        .init(id: "e\(daysAgo)", customMetricId: "m1", value: value, unit: unit, measuredAt: stamp(daysAgo))
    }

    private static func own(
        _ metrics: [CustomMetricDTO], entries: [CustomMetricEntryDTO] = [], stored: [WidgetSnapshot.MetricGlance] = []
    ) -> [WidgetSnapshot.MetricGlance] {
        WidgetSnapshot.MetricGlance.ownMetrics(metrics, loaded: { _ in entries }, stored: stored, calendar: calendar)
    }

    @Test("Only own metrics with a value are offered, under their own name and unit")
    func ownMetricsWithData() {
        let glances = Self.own([Self.metric("m1", value: 31.5), Self.metric("m2", value: nil)])
        #expect(glances.map(\.kindRaw) == [WidgetValueChoice.own("m1")])
        #expect(glances.first?.title == "Name m1")
        #expect(glances.first?.formattedValue == CustomMetricFormat.number(31.5, decimals: 1))
        #expect(glances.first?.unit == "kg")
    }

    @Test("The line grows by a day with each new value and drops what is newer than the newest")
    func ownMetricLine() {
        let first = Self.own([Self.metric("m1", value: 30, daysAgo: 1)])
        let second = Self.own([Self.metric("m1", value: 31)], stored: first)
        #expect(second.first?.trend.map(\.value) == [30, 31])
        // The value of today was deleted elsewhere.
        let third = Self.own([Self.metric("m1", value: 30, daysAgo: 1)], stored: second)
        #expect(third.first?.trend.map(\.value) == [30])
        // Another unit is another scale.
        let renamed = Self.own([Self.metric("m1", value: 68, unit: "lb")], stored: second)
        #expect(renamed.first?.trend.map(\.value) == [68])
    }

    @Test("Loaded values are the whole line")
    func ownMetricLoaded() {
        let stored = Self.own([Self.metric("m1", value: 99, daysAgo: 5)])
        let entries = [Self.entry(31, daysAgo: 0), Self.entry(29, daysAgo: 2), Self.entry(28, daysAgo: 2.1)]
        let glances = Self.own([Self.metric("m1", value: 31)], entries: entries, stored: stored)
        #expect(glances.first?.trend.map(\.value) == [29, 31])
    }

    @Test("A value entered offline adds its day and keeps the stored line")
    func ownMetricOffline() {
        let stored = Self.glance(WidgetValueChoice.own("m1"), "30", trend: [27, 28, 29, 30])
        let kg = WidgetSnapshot.MetricGlance(
            kindRaw: stored.kindRaw, title: "Name m1", symbol: "x", formattedValue: "30", unit: "kg",
            recordedAt: stored.trend[3].date, trend: stored.trend
        )
        let waiting = CustomMetricEntryDTO(
            id: "optimistic-1", customMetricId: "m1", value: 31, unit: "kg", measuredAt: Self.stamp(0)
        )
        #expect(waiting.isWaitingForServer)
        let metric = Self.metric("m1", value: 30, daysAgo: 1)
        let glance = Self.own([metric], entries: [waiting], stored: [kg]).first
        #expect(glance?.formattedValue == CustomMetricFormat.number(31, decimals: 1))
        #expect(glance?.trend.map(\.value) == [27, 28, 29, 30, 31])
        // With the page of the metric loaded, that page is the line.
        let loaded = Self.own([metric], entries: [waiting, Self.entry(30, daysAgo: 1)], stored: [kg]).first
        #expect(loaded?.trend.map(\.value) == [30, 31])
    }

    @Test("The mood is its newest level with one point per day")
    func moodGlance() {
        let moods = [
            MoodEntry(id: "a", recordedAt: Self.now, score: 4),
            MoodEntry(id: "b", recordedAt: Self.now.addingTimeInterval(-3600), score: 2),
            MoodEntry(id: "c", recordedAt: Self.now.addingTimeInterval(-Self.day), score: 3)
        ]
        let glance = WidgetSnapshot.MetricGlance.mood(moods, calendar: Self.calendar)
        #expect(glance?.formattedValue == "4")
        #expect(glance?.trend.map(\.value) == [3, 4])
        #expect(WidgetSnapshot.MetricGlance.mood([], calendar: Self.calendar) == nil)
    }

    // MARK: The snapshot

    @Test("Every writer keeps the personal values, and they reload only this widget")
    func writersKeepPersonalValues() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("my-value-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = WidgetSnapshotStore(url: url)
        let reloads = Reloads()
        let writer = WidgetSnapshotWriter(
            store: store, reloader: .init(reload: { reloads.add($0) }, reloadAll: {})
        )
        let own = Self.glance(WidgetValueChoice.own("m1"), "31")
        let mood = Self.glance(WidgetValueChoice.mood, "4")
        writer.refreshOwnMetrics { _ in [own] }
        writer.refreshMoodGlance(mood)
        await writer.drainPendingWrites()
        #expect(store.read()?.personalGlances.map(\.kindRaw) == [own.kindRaw, mood.kindRaw])
        #expect(Set(reloads.kinds) == [WidgetKind.latestMeasurement, WidgetKind.overview])

        writer.refresh(medications: [], derivedIntakes: [], now: Self.now)
        writer.refreshMood(recentMood: .init(score: 2, loggedAt: Self.now), now: Self.now)
        writer.refreshHealthScore(.init(score: 82, band: "green", resolvedAt: Self.now))
        writer.refreshLatestMeasurement(Self.glance("weight").latest, glances: [Self.glance("weight")])
        writer.refreshRings([])
        await writer.drainPendingWrites()
        #expect(store.read()?.personalGlances.count == 2)

        // Each part replaces its own and leaves the other.
        writer.refreshOwnMetrics { _ in [] }
        await writer.drainPendingWrites()
        #expect(store.read()?.personalGlances.map(\.kindRaw) == [mood.kindRaw])
        try await writer.reset()
        #expect(store.read()?.personalGlances.isEmpty == true, "nothing stays for the next account")
    }

    private final class Reloads: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []

        var kinds: [String] {
            lock.withLock { stored }
        }

        func add(_ kind: String) {
            lock.withLock { stored.append(kind) }
        }
    }

    // MARK: The words of a block

    @Test("An own metric hides its name with its value, an old value names its day")
    func blockContent() {
        var content = WidgetReadingContent(
            kindRaw: WidgetValueChoice.own("m1"), title: "Griffkraft", symbol: "x", value: "31", unit: "kg", taken: "19:40"
        )
        content.generalTitle = "Eigene Metrik"
        #expect(content.spoken.text(isHidden: true) == "Eigene Metrik")
        #expect(content.spoken.text(isHidden: false) == "Griffkraft: 31 kg, 19:40")
        #expect(content.valueLine == "31 kg")
        #expect(content.cornerLine == "Griffkraft kg")
        content.day = "gestern"
        #expect(content.valueLine == "31 kg, gestern")
        #expect(content.cornerLine == "Griffkraft, gestern")

        let empty = WidgetReadingEmpty(text: "Noch kein Wert", title: "Griffkraft", generalTitle: "Eigene Metrik")
        #expect(empty.line == "Griffkraft: Noch kein Wert")
        #expect(empty.spoken.text(isHidden: true) == "Eigene Metrik")
        #expect(WidgetReadingEmpty(text: "Noch keine Messungen").spoken.full == "Noch keine Messungen")
    }

    @Test("Only a reading of an earlier day says when it is from")
    func earlierDay() {
        let german = Locale(identifier: "de")
        func day(_ daysAgo: Double) -> String? {
            WidgetReadingAge.earlierDay(
                for: Self.now.addingTimeInterval(-daysAgo * Self.day), now: Self.now, calendar: Self.calendar, locale: german
            )
        }
        #expect(day(0) == nil)
        #expect(day(-1) == nil, "a skewed stamp reads as now")
        #expect(day(1) == "gestern")
        #expect(day(40)?.isEmpty == false)

        func short(_ daysAgo: Double) -> String? {
            WidgetReadingAge.shortDay(
                for: Self.now.addingTimeInterval(-daysAgo * Self.day), now: Self.now, calendar: Self.calendar, locale: german
            )
        }
        #expect(short(0) == nil)
        #expect(short(1) == "Di")
        #expect(short(400) == "18.11.25")

        func circle(_ daysAgo: Double) -> String? {
            WidgetReadingAge.circleDay(
                for: Self.now.addingTimeInterval(-daysAgo * Self.day), now: Self.now, calendar: Self.calendar, locale: german
            )
        }
        #expect(circle(0) == nil)
        #expect(circle(1) == "Di")
        #expect(circle(35) == "18.11.")
        #expect(circle(400) == "2025", "a date without its year would read as this year's")
    }
}
