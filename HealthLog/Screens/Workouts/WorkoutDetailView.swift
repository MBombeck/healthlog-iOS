import Charts
import MapKit
import SwiftUI

/// Workout-Detail-Surface.
///
/// Extended with HR-time-series chart + GPS-route map.
///
/// Zeigt Stats des kanonischen Workouts (Dauer, Distanz, Avg/Max HR,
/// Kalorien, Quelle) plus, wenn vorhanden:
///   - HR-Chart (SwiftUI Charts) aus lokalen HealthKit-Samples zwischen
///     `startedAt` und `endedAt` — server ships avg/max/min but never
///     the per-second curve, so the chart is HK-direct.
///   - GPS-Route (MapKit) aus `WorkoutRoute.geometry` (GeoJSON LineString)
///     vom Server. Auto-zoom-to-fit per `MapCameraPosition`.
///
/// **Empty-Tolerance:** beide Sections rendern unsichtbar, wenn die
/// Daten fehlen (Withings hat kein GPS, manuelle Einträge keine HR-
/// Samples, HK-Auth verweigert → leere Series). Der Hero + StatsGrid
/// bleibt immer sichtbar, weil er sich aus dem Listen-DTO zieht.
struct WorkoutDetailView: View {
    /// Listen-Row als Cache-First Anker. Detail-Refresh überschreibt
    /// `store.detail`, der Body re-rendert dann mit den reicheren Feldern.
    let workout: WorkoutListEntryDTO

    @Environment(WorkoutsStore.self) private var store
    @Environment(AuthStore.self) private var authStore: AuthStore?
    @Environment(\.dismiss) private var dismiss
    /// Beside the list the next workout takes this page's place after a
    /// delete; going back would leave the list.
    @Environment(\.hlIsDetailColumn) private var isDetailColumn
    /// What Apple Health knows of this workout's zones
    /// (`WorkoutDetailView+Zones.swift`).
    @State var appleZones = WorkoutZonesLookup()

    /// Aufgelöste Detail-Quelle: bevorzugt das frisch geladene
    /// `store.detail`, fällt auf die übergebene Liste-Row zurück solange
    /// der Detail-Round-Trip noch in-flight ist. So bleibt der Screen
    /// vom ersten Frame an befüllt.
    ///
    /// Internal (not `private`) so the enrichment sections in
    /// `WorkoutDetailView+Enrichment.swift` can read it across the extension
    /// boundary (Swift `private` is file-scoped).
    var resolved: WorkoutListEntryDTO {
        if let d = store.detail, d.id == workout.id {
            return d
        }
        return workout
    }

    var body: some View {
        HLPage {
            heroCard
            figures
            performanceSection
            hrZoneSection
            hrChartSection
            splitsSection
            sportContextSection
            routeMapSection
            sourceCard
            if let deleteError = store.deleteError {
                HLFormErrorText(deleteError)
            }
        }
        .hlSubpageTitle(verbatim: WorkoutFormatter.sportTitle(resolved.sportType))
        .hlPageActions(deleteActions)
        .hlDeleteConfirmation()
        .task(id: workout.id) {
            await store.loadDetail(id: workout.id)
        }
        .task(id: appleWorkoutID) { await loadAppleZones() }
    }

    /// The page's one key figure: the duration, the date under it. The sport
    /// is the navigation title and is not repeated here.
    private var heroCard: some View {
        HLCard {
            VStack(alignment: .leading, spacing: HLSpace.xxs) {
                if let duration = WorkoutFormatter.duration(resolved.durationSec) {
                    // A stopwatch length ("1:02:03") has no `HLUnit`, so it
                    // takes the hero value role directly.
                    Text(duration)
                        .hlText(.heroValue)
                        .accessibilityLabel(Text("Dauer \(duration)"))
                }
                if let start = resolved.startedAt {
                    Text(HLDateFormat.dateTime(start, style: .complete))
                        .hlText(.pageSubtitle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The workout's figures in the statistic raster of every detail page.
    @ViewBuilder
    private var figures: some View {
        let cells = Self.figureCells(resolved)
        if !cells.isEmpty {
            HLStatGrid(cells: cells, minimumCellWidth: HLLayout.statCellWideMinWidth)
        }
    }

    /// The figures a workout carries, in reading order; a missing or zero
    /// value has no cell. The altitude gain of the provider's metadata stands
    /// in for a missing elevation, never beside it: both are the same figure.
    static func figureCells(_ workout: WorkoutListEntryDTO) -> [HLStatCell] {
        func cell(
            _ label: String,
            _ value: Double?,
            _ unit: HLUnit,
            fractionDigits: ClosedRange<Int> = 0 ... 0
        ) -> HLStatCell? {
            guard let value, value > 0 else { return nil }
            return HLStatCell(label: label, value: value, unit: unit, fractionDigits: fractionDigits)
        }
        let distance = workout.distanceM.map { WorkoutFormatter.distanceReading(metres: $0) }
        let elevation = workout.elevationM.flatMap { $0 > 0 ? $0 : nil } ?? workout.metadata?.altitudeGainMeter
        return [
            cell(
                String(localized: "Distance"),
                distance?.value,
                distance?.unit ?? .plain,
                fractionDigits: distance?.fractionDigits ?? 0 ... 0
            ),
            cell(String(localized: "workout.stat.calories"), workout.activeEnergyKcal, .kilocalories),
            cell(String(localized: "workout.stat.avgHeartRate"), workout.avgHr, .beatsPerMinute),
            cell(String(localized: "workout.stat.maxHeartRate"), workout.maxHr, .beatsPerMinute),
            // The label already says "steps"; the figure stands alone.
            cell(String(localized: "Steps"), workout.stepCount.map(Double.init), .plain),
            cell(String(localized: "Höhenmeter"), elevation, .meters), // i18n-guard: allow, the catalog key of the old tile
            cell(
                String(localized: "Strain"),
                strain(performance: workout.performance, metadata: workout.metadata),
                .plain,
                fractionDigits: 1 ... 1
            ),
            cell(String(localized: "Aufgezeichnet"), normalizedPercent(workout.metadata?.percentRecorded), .percent)
        ].compactMap(\.self)
    }

    /// WHOOP reports `percent_recorded` as a 0–1 fraction; some providers ship
    /// 0–100. Normalize to a 0–100 percentage, dropping nil / non-positive.
    nonisolated static func normalizedPercent(_ raw: Double?) -> Double? {
        guard let raw, raw > 0 else { return nil }
        return raw <= 1 ? raw * 100 : raw
    }

    // MARK: - HR chart section

    @ViewBuilder
    private var hrChartSection: some View {
        // Only this workout's curve: the store is shared, and the curve it
        // holds may still be the previous workout's while this one loads.
        if let curve = store.hrCurve(for: workout.id), !curve.samples.isEmpty {
            HLCard("Heart rate") {
                HRChart(curve: curve, avg: resolved.avgHr, max: resolved.maxHr)
                    .frame(height: HLChartStyle.height(.side))
                    .accessibilityLabel(Self.hrAccessibilityLabel(curve: curve))
            }
        }
    }

    /// Builds an a11y summary like "Heart rate, 412 data points, from 96 to
    /// 178 bpm." so VoiceOver users get a description instead of drowning in
    /// the chart axis. Catalog copy (was a fixed German sentence).
    static func hrAccessibilityLabel(samples: [WorkoutHRSample]) -> String {
        hrAccessibilityLabel(curve: WorkoutHRCurve(workoutID: "", samples: samples))
    }

    /// The summary over the FULL series: count, minimum and maximum come from
    /// every sample, not from the thinned copy the chart plots.
    static func hrAccessibilityLabel(curve: WorkoutHRCurve) -> String {
        guard !curve.samples.isEmpty else { return String(localized: "workout.hr.a11y.unavailable") }
        let min = Int(curve.minimumBPM.rounded())
        let max = Int(curve.maximumBPM.rounded())
        return String(localized: "workout.hr.a11y.summary \(curve.samples.count) \(min) \(max)")
    }

    // MARK: - Route map section

    @ViewBuilder
    private var routeMapSection: some View {
        if let coords = Self.routeCoordinates(from: resolved.route), coords.count >= 2 {
            HLCard("Distance") {
                RouteMap(coordinates: coords)
                    .frame(height: HLChartStyle.height(.side))
                    .clipShape(RoundedRectangle(cornerRadius: HLRadius.md, style: .continuous))
                    .accessibilityLabel(Self.routeAccessibilityLabel(count: coords.count))
            }
        }
    }

    /// Decodes a GeoJSON LineString into CLLocationCoordinate2D. GeoJSON
    /// stores `[lon, lat, alt?]` per Apple's convention; CoreLocation
    /// reads `(lat, lon)` so the swap happens once here at the boundary.
    static func routeCoordinates(from route: WorkoutRouteDTO?) -> [CLLocationCoordinate2D]? {
        guard let route else { return nil }
        let normalisedType = route.geometry.type.lowercased()
        // Be tolerant of casing; web sometimes ships "lineString" by
        // accident depending on the serializer.
        guard normalisedType == "linestring" else { return nil }
        let points: [CLLocationCoordinate2D] = route.geometry.coordinates.compactMap { pair in
            guard pair.count >= 2 else { return nil }
            return CLLocationCoordinate2D(latitude: pair[1], longitude: pair[0])
        }
        return points.isEmpty ? nil : points
    }

    static func routeAccessibilityLabel(count: Int) -> String {
        String(localized: "workouts.detail.route.a11y \(count)")
    }

    // MARK: - Delete (server 1.51, #217)

    private var accountAccess: AccountAccess? {
        guard let authStore, case let .authenticated(user) = authStore.phase else { return nil }
        return user.accountAccess
    }

    /// Delete in the page's menu, for every source, on the person's own
    /// record and on a server that deletes synced workouts
    /// (``WorkoutDeletePolicy``). The question says the web's words and, for
    /// a workout from Apple Health, that it stays there.
    private var deleteActions: HLTabHeaderActions {
        guard WorkoutDeletePolicy.isOffered(
            access: accountAccess,
            serverVersion: KnownServerVersion.observed.value
        ) else { return .none }
        let id = workout.id
        return [
            .more(identifier: "workouts.detail.menu") {
                HLDeleteMenuItem(.confirmed(
                    title: "workouts.delete.title",
                    message: WorkoutDeletePolicy.messageKey(source: resolved.source)
                ) {
                    if await store.delete(id: id), !isDetailColumn { dismiss() }
                })
            }
        ]
    }

    // MARK: - Source card

    private var sourceCard: some View {
        HLCard("workouts.detail.source.title") {
            // The source only; the raw external ID was developer
            // information.
            HLFactRow("Data source", value: WorkoutDetailView.sourceLabel(resolved.source))
        }
    }

    /// Maps the wire `APPLE_HEALTH` / `WITHINGS` / `MANUAL` enum onto a
    /// human-readable label (brand names verbatim, "Manual" from the catalog).
    ///
    /// **#115 R3 (server v1.39.6)** — one table for every source surface:
    /// the brands, `EXTERNAL` ("External" / "Extern", a workout posted through
    /// the narrow `workouts:write` bridge token) and the neutral "Unknown
    /// source" for a token this build cannot name all come from
    /// `SourcePriorityRow.localizedLabel(forSource:)`, the table resolved to
    /// the reader's language, because this surface renders a plain `String`.
    static func sourceLabel(_ raw: String) -> String {
        SourcePriorityRow.localizedLabel(forSource: raw)
    }
}

// MARK: - HR chart

/// Per-workout HR-time-series renderer. Reuses the single-accent
/// `HLChartTints.series` ramp so the chart reads as part of the
/// dashboard's tonal-mono surface. Avg + Max overlays use dashed
/// RuleMarks (Theme-2.0 §C — no AreaMarks, no solid fills).
struct HRChart: View {
    /// The thinned series the chart draws (at most `LTTB.seriesPlotThreshold`).
    let samples: [WorkoutHRSample]
    /// How many raw samples the curve has; the audio graph summary names it.
    let sampleCount: Int
    let avg: Double?
    let max: Double?

    init(curve: WorkoutHRCurve, avg: Double?, max: Double?) {
        samples = curve.plotted
        sampleCount = curve.samples.count
        self.avg = avg
        self.max = max
    }

    /// Canonical scrub-to-read (AUDIT-FINAL §H1): touch the trace to
    /// read bpm-at-time, identical to every other chart.
    @State private var selectedDate: Date?

    var body: some View {
        Chart {
            ForEach(samples) { sample in
                LineMark(
                    x: .value("Time", sample.timestamp),
                    y: .value("HR", sample.bpm)
                )
                .interpolationMethod(HLChartStyle.seriesInterpolation)
                .foregroundStyle(HLChartTints.series)
                .lineStyle(StrokeStyle(lineWidth: HLChartStyle.lineWidth, lineCap: .round, lineJoin: .round))
            }
            if let avg, avg > 0 {
                RuleMark(y: .value("Average", avg))
                    .foregroundStyle(HLChartTints.seriesLow)
                    .lineStyle(StrokeStyle(lineWidth: HLChartGrid.thresholdWidth, dash: HLChartGrid.thresholdDash))
                    .annotation(position: .trailing, alignment: .leading) {
                        Text("Ø \(Int(avg.rounded()))")
                            .font(.hlCaption.monospacedDigit())
                            .foregroundStyle(HLText.tertiary)
                    }
            }
            if let max, max > 0 {
                RuleMark(y: .value("Max", max))
                    .foregroundStyle(HLColor.statusWarn.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: HLChartGrid.thresholdWidth, dash: HLChartGrid.thresholdDash))
            }
            // Canonical scrub overlay.
            HLChartScrubber.marks(
                selectedDate: selectedDate,
                in: samples,
                date: \.timestamp,
                value: \.bpm
            ) { sample in
                HLScrubCallout(
                    title: HLTimeFormat.time(sample.timestamp),
                    value: "\(Int(sample.bpm.rounded()))",
                    unit: "bpm"
                )
            }
        }
        // The shared axes: values on the left with the unit, the app's one
        // date-axis rule below (time of day for a session).
        .hlChartAxes(dates: samples.map(\.timestamp), unit: String(localized: "bpm"))
        .hlChartScrub($selectedDate) { date in
            guard let nearest = HLChartScrubber.nearest(to: date, in: samples, date: \.timestamp) else { return nil }
            return String(localized: "\(HLTimeFormat.time(nearest.timestamp)): \(Int(nearest.bpm.rounded())) bpm")
        }
        // ChartAXCoverageTests gate: every Chart must wire an
        // `AXChartDescriptor` so VoiceOver can audio-graph the series.
        .accessibilityChartDescriptor(HLChartDescriptor(makeAXDescriptor()))
    }

    private func makeAXDescriptor() -> AXChartDescriptor {
        let points = samples.map { sample in
            (
                x: sample.timestamp.timeIntervalSince1970,
                y: sample.bpm,
                xLabel: HLTimeFormat.time(sample.timestamp)
            )
        }
        let summary: String = {
            if samples.isEmpty {
                return String(localized: "No heart rate data")
            }
            let count = sampleCount
            if let avg, avg > 0 {
                return String(
                    localized: "workout.hr.chart.summary \(count) \(Int(avg.rounded()))"
                )
            }
            return String(localized: "\(count) heart rate values")
        }()
        return HLChartAX.singleSeries(
            title: String(localized: "Heart rate"),
            summary: summary,
            xAxisTitle: String(localized: "Time"),
            yAxisTitle: String(localized: "bpm"),
            seriesName: String(localized: "Heart rate"),
            points: points,
            yValueLabel: { v in "\(Int(v.rounded())) bpm" }
        )
    }
}

// MARK: - Route map

/// MapKit polyline view with auto-zoom-to-fit. iOS-18+ uses the
/// SwiftUI `Map(position:)` initialiser + `MapPolyline` content so the
/// view stays declarative.
struct RouteMap: View {
    let coordinates: [CLLocationCoordinate2D]

    @State private var camera: MapCameraPosition

    init(coordinates: [CLLocationCoordinate2D]) {
        self.coordinates = coordinates
        _camera = State(initialValue: .region(RouteMap.fittedRegion(for: coordinates)))
    }

    var body: some View {
        Map(position: $camera) {
            MapPolyline(coordinates: coordinates)
                .stroke(HLChartTints.series, lineWidth: 4)
            if let first = coordinates.first {
                Marker("workout.route.start", systemImage: "flag.fill", coordinate: first)
                    .tint(HLColor.statusOK)
            }
            if let last = coordinates.last, coordinates.count > 1 {
                Marker("workout.route.finish", systemImage: "flag.checkered", coordinate: last)
                    .tint(HLColor.statusBad)
            }
        }
        .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
        .allowsHitTesting(true)
    }

    /// Computes the bounding box of the polyline and inflates it by 20%
    /// on each side so the line never kisses the frame edge. Falls back
    /// to a default-zoom city block when the polyline is degenerate.
    static func fittedRegion(for coords: [CLLocationCoordinate2D]) -> MKCoordinateRegion {
        guard let first = coords.first else {
            return MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: 0, longitude: 0),
                span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)
            )
        }
        var minLat = first.latitude
        var maxLat = first.latitude
        var minLon = first.longitude
        var maxLon = first.longitude
        for c in coords {
            minLat = Swift.min(minLat, c.latitude)
            maxLat = Swift.max(maxLat, c.latitude)
            minLon = Swift.min(minLon, c.longitude)
            maxLon = Swift.max(maxLon, c.longitude)
        }
        let center = CLLocationCoordinate2D(
            latitude: (minLat + maxLat) / 2,
            longitude: (minLon + maxLon) / 2
        )
        // 1.4 inflate factor → 20% padding on each side; minimum span
        // floor keeps degenerate "stand in one spot" routes from
        // collapsing to a single-point view.
        let latDelta = Swift.max((maxLat - minLat) * 1.4, 0.002)
        let lonDelta = Swift.max((maxLon - minLon) * 1.4, 0.002)
        return MKCoordinateRegion(
            center: center,
            span: MKCoordinateSpan(latitudeDelta: latDelta, longitudeDelta: lonDelta)
        )
    }
}

// MARK: - Delete policy

/// Who may delete a workout and what the question says (server 1.51.0,
/// #217). Pure, for the tests.
enum WorkoutDeletePolicy {
    /// The first server that deletes a workout of any source and keeps a later
    /// sync from bringing it back. There is no feature key; an older server
    /// refuses a synced workout, so the menu stays away from it entirely.
    static let minimumServerVersion = "1.51.0"

    /// The owner on their own record, never a delegate's view of someone
    /// else's, like the web; and a server from 1.51 on.
    nonisolated static func isOffered(access: AccountAccess?, serverVersion: String?) -> Bool {
        guard let serverVersion,
              ServerVersionInfo(version: serverVersion).isAtLeast(minimumServerVersion) else { return false }
        let access = access ?? .ownerOnly
        return access.active == nil && access.recordKind == .self
    }

    /// Deleting in HealthLog leaves the sample in Apple Health; the question
    /// says so for a workout that came from there.
    nonisolated static func messageKey(source: String) -> LocalizedStringKey {
        source == "APPLE_HEALTH" ? "workouts.delete.message.appleHealth" : "workouts.delete.message"
    }
}
