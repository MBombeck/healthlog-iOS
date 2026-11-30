import SwiftUI
import WidgetKit

// MARK: - HealthLog watch complications

//
// **Watch-face complications.**
// Glanceable next-due dose + today's compliance, the Personal Health Score
// ring, and the latest measurement on the watch face. Each reads the
// `WatchSnapshot` the watch app persists into the shared App Group container
// (`WatchSnapshotStore`), which the app keeps fresh from the phone's
// WatchConnectivity push — so the complications are offline-safe and never do a
// network round-trip. Every numeric branch is `.isFinite`-guarded / clamped and
// degrades to an em-dash when the value is absent.

@main
struct HealthLogWatchWidgetsBundle: WidgetBundle {
    var body: some Widget {
        NextDoseComplication()
        HealthScoreComplication()
        LatestMeasurementComplication()
    }
}

// MARK: - Deep links (open the WATCH app to the matching tab)

enum WatchComplicationDeepLink {
    static let nextDose = URL(string: "healthlog://medications")
    static let measurement = URL(string: "healthlog://measure")
    /// The watch has no in-app score surface; tapping the score ring opens the
    /// app to its default (Medications) view rather than a dead link.
    static let healthScore = URL(string: "healthlog://medications")
}

// MARK: - Em-dash helper

enum WatchComplicationFormat {
    /// The canonical "no value" glyph the complications paint when a reading is
    /// absent or non-finite — mirrors the app/widget em-dash doctrine.
    static let emDash = "—"
}

// MARK: - Staleness

/// **Watch-side mirror of `WidgetTimelinePolicy`'s staleness rule.**
///
/// The complications read the last `WatchSnapshot` the phone pushed. When the
/// phone hasn't pushed in a long time (asleep / out of range across a weekend)
/// that snapshot's next-dose + today's counts go stale — but the 15-min
/// re-read backstop just re-reads the SAME stale blob, so a Lock-Screen-style
/// glance would keep showing Friday's dose / Friday's ring as if it were
/// today's. The complication target compiles neither `HealthLog/WidgetShared`
/// nor the app target, so it can't call `WidgetTimelinePolicy` directly; this
/// mirrors its thresholds VERBATIM (16 h next-dose cutoff; compliance cut at
/// the local-day rollover, 24 h max age). The numbers are the single rule the
/// tests pin on `WidgetTimelinePolicy` — keep them in sync.
enum WatchComplicationStaleness {
    /// Mirror of `WidgetTimelinePolicy.nextDoseStaleThreshold`.
    static let nextDoseThreshold: TimeInterval = 16 * 60 * 60
    /// Mirror of `WidgetTimelinePolicy.complianceStaleMaxAge`.
    static let complianceMaxAge: TimeInterval = 24 * 60 * 60

    /// `true` when the snapshot's next dose is too old to trust (suppress it).
    static func isNextDoseStale(generatedAt: Date, now: Date = Date()) -> Bool {
        now.timeIntervalSince(generatedAt) > nextDoseThreshold
    }

    /// `true` when the snapshot's today-counts are no longer today's: a prior
    /// local day (midnight rollover) or > 24 h old.
    static func isComplianceStale(
        generatedAt: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        if !calendar.isDate(generatedAt, inSameDayAs: now) { return true }
        return now.timeIntervalSince(generatedAt) > complianceMaxAge
    }
}

// MARK: - Next dose + today's compliance

struct NextDoseEntry: TimelineEntry {
    let date: Date
    let snapshot: WatchSnapshot
    /// Next dose too old to trust (suppress the dose glance).
    var isDoseStale: Bool = false
    /// Today-counts from an earlier local day / > 24 h old.
    var isComplianceStale: Bool = false

    /// The dose the complication shows, or `nil` when none is open or the
    /// snapshot is too old to trust it. H2: a due dose whose state is from
    /// more than two hours before its time is not named as next
    /// (``WatchSnapshot/nextOpenDose(now:)``, the phone widget's rule).
    var openDose: WatchSnapshot.Dose? {
        isDoseStale ? nil : snapshot.nextOpenDose(now: date)
    }

    /// Lifts the complication in the Smart Stack around the dose's slot.
    var relevance: TimelineEntryRelevance? {
        TimelineEntryRelevance(score: NextDoseRelevance.relevance(for: openDose?.scheduledAt, now: date))
    }
}

struct NextDoseProvider: TimelineProvider {
    func placeholder(in _: Context) -> NextDoseEntry {
        NextDoseEntry(date: Date(), snapshot: .placeholder)
    }

    func getSnapshot(in _: Context, completion: @escaping (NextDoseEntry) -> Void) {
        completion(makeEntry(WatchSnapshotStore().read() ?? .placeholder))
    }

    func getTimeline(in _: Context, completion: @escaping (Timeline<NextDoseEntry>) -> Void) {
        let now = Date()
        let entry = makeEntry(WatchSnapshotStore().read() ?? .placeholder, at: now)
        // The relevance window edges get their own entries, so the Smart Stack
        // ranking changes at the edge and not only at the next re-read.
        // H2: and at each dose time where the trust rule flips.
        let edges = (NextDoseRelevance.boundaries(for: entry.openDose?.scheduledAt, after: now)
            + entry.snapshot.doseTrustBoundaries(after: now))
            .sorted()
            .map { makeEntry(entry.snapshot, at: $0) }
        // Re-read every 15 min so the next-dose / compliance stays current even
        // without a fresh push (the watch app reloads on every push too).
        let next = now.addingTimeInterval(15 * 60)
        // M10: an entry at local midnight, so the dose line turns honest at the
        // day change and not only at the next re-read WidgetKit grants.
        let dayEdges = entry.snapshot.todayBoundaries(after: now).map { makeEntry(entry.snapshot, at: $0) }
        let later = (edges + dayEdges).sorted { $0.date < $1.date }
        completion(Timeline(entries: [entry] + later, policy: .after(next)))
    }

    private func makeEntry(_ snapshot: WatchSnapshot, at now: Date = Date()) -> NextDoseEntry {
        NextDoseEntry(
            date: now,
            snapshot: snapshot,
            // M10: the day rule as well as the 16 h cut-off.
            isDoseStale: snapshot.isNextDoseStale(now: now),
            isComplianceStale: WatchComplicationStaleness.isComplianceStale(generatedAt: snapshot.generatedAt, now: now)
        )
    }
}

struct NextDoseComplication: Widget {
    let kind = "dev.healthlog.app.watch.nextDose"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: NextDoseProvider()) { entry in
            NextDoseComplicationView(
                snapshot: entry.snapshot,
                isDoseStale: entry.isDoseStale,
                isComplianceStale: entry.isComplianceStale
            )
            .containerBackground(.clear, for: .widget)
            .widgetURL(WatchComplicationDeepLink.nextDose)
        }
        // Localized via the widget extension's own Localizable.xcstrings (the
        // gallery name/description render English-only otherwise for DE).
        .configurationDisplayName(LocalizedStringResource("Next dose"))
        .description(LocalizedStringResource("Your next medication dose and today's adherence."))
        .supportedFamilies([
            .accessoryCircular,
            .accessoryCorner,
            .accessoryInline,
            .accessoryRectangular
        ])
    }
}

private struct NextDoseComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let snapshot: WatchSnapshot
    /// When set, suppress the (out-of-date) next dose glance.
    var isDoseStale = false
    /// When set, the today-counts are yesterday's: show em-dash.
    var isComplianceStale = false

    /// The soonest actionable dose, or `nil` when there is none — OR when the
    /// snapshot is too stale to trust it: a stale dose must
    /// never be surfaced as if it were still due today.
    private var nextDose: WatchSnapshot.Dose? {
        NextDoseEntry(date: .now, snapshot: snapshot, isDoseStale: isDoseStale).openDose
    }

    /// Compliance ring fill — 0 while stale so yesterday's fraction isn't
    /// painted as today's.
    private var complianceFraction: Double {
        isComplianceStale ? 0 : snapshot.complianceFraction
    }

    /// Centre count text — an em-dash while the counts are stale.
    private var takenText: String {
        isComplianceStale ? WatchComplicationFormat.emDash : "\(snapshot.takenCount)"
    }

    /// "x/y" today-counts line — em-dash while stale.
    private var countsText: String {
        isComplianceStale
            ? WatchComplicationFormat.emDash
            : "\(snapshot.takenCount)/\(snapshot.scheduledCount)"
    }

    var body: some View {
        switch family {
        case .accessoryInline:
            inline
        case .accessoryCircular:
            circular
        case .accessoryCorner:
            corner
        case .accessoryRectangular:
            rectangular
        default:
            circular
        }
    }

    private var inline: some View {
        if let dose = nextDose {
            // Redact the diagnosis-implying med name when the
            // wrist is down / face locked / always-on dimmed.
            Label {
                Text("\(dose.medicationName) \(dose.scheduledAt, format: .dateTime.hour().minute())")
            } icon: {
                Image(systemName: dose.isInjection ? "syringe" : "pills.fill")
            }
            .privacySensitive()
        } else if isDoseStale {
            // Snapshot too old to trust: prompt to open the app
            // instead of an "All done" that could be a false reassurance.
            Label("Open iPhone app", systemImage: "exclamationmark.arrow.circlepath")
                .privacySensitive()
        } else {
            // `.privacySensitive()` here only to unify the branch type with the
            // redacted dose branch; "All done" carries no PHI.
            Label("All done", systemImage: "checkmark.circle")
                .privacySensitive()
        }
    }

    private var circular: some View {
        Gauge(value: complianceFraction) {
            Image(systemName: isComplianceStale ? "exclamationmark.arrow.circlepath" : "pills.fill")
                .widgetLayer(.statusSymbol, in: .watchNextDose)
        } currentValueLabel: {
            Text(takenText)
                .widgetLayer(.primaryValue, in: .watchNextDose)
        }
        .gaugeStyle(.accessoryCircularCapacity)
    }

    private var corner: some View {
        Image(systemName: cornerSymbol)
            .font(.title2)
            .widgetLayer(.statusSymbol, in: .watchNextDose)
            .widgetLabel {
                if let dose = nextDose {
                    Text("\(dose.scheduledAt, format: .dateTime.hour().minute())")
                } else if isDoseStale {
                    Text("Open iPhone app")
                } else {
                    Text("All done")
                }
            }
    }

    private var cornerSymbol: String {
        if isDoseStale { return "exclamationmark.arrow.circlepath" }
        return nextDose == nil ? "checkmark.circle.fill" : "pills.fill"
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: WidgetMetrics.lineSpacing) {
            if let dose = nextDose {
                Label {
                    // Redact PHI med name on the locked/dimmed face.
                    Text(dose.medicationName).font(.headline).lineLimit(1).privacySensitive()
                } icon: {
                    Image(systemName: dose.isInjection ? "syringe" : "pills.fill")
                        .widgetLayer(.statusSymbol, in: .watchNextDose)
                }
                Text("\(dose.scheduledAt, format: .dateTime.hour().minute())")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if isDoseStale {
                Label("Open iPhone app", systemImage: "exclamationmark.arrow.circlepath")
                    .font(.headline)
            } else {
                Label("All done", systemImage: "checkmark.circle")
                    .font(.headline)
            }
            Text(countsText)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Personal Health Score ring

struct HealthScoreEntry: TimelineEntry {
    let date: Date
    let glance: WatchSnapshot.HealthScoreGlance?
}

struct HealthScoreProvider: TimelineProvider {
    func placeholder(in _: Context) -> HealthScoreEntry {
        HealthScoreEntry(date: Date(), glance: nil)
    }

    func getSnapshot(in _: Context, completion: @escaping (HealthScoreEntry) -> Void) {
        completion(HealthScoreEntry(date: Date(), glance: WatchSnapshotStore().read()?.healthScore))
    }

    func getTimeline(in _: Context, completion: @escaping (Timeline<HealthScoreEntry>) -> Void) {
        let glance = WatchSnapshotStore().read()?.healthScore
        let entry = HealthScoreEntry(date: Date(), glance: glance)
        let next = Date().addingTimeInterval(15 * 60)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

struct HealthScoreComplication: Widget {
    let kind = "dev.healthlog.app.watch.healthScore"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: HealthScoreProvider()) { entry in
            HealthScoreComplicationView(glance: entry.glance)
                .containerBackground(.clear, for: .widget)
                .widgetURL(WatchComplicationDeepLink.healthScore)
        }
        .configurationDisplayName(LocalizedStringResource("Health score"))
        .description(LocalizedStringResource("Your latest Personal Health Score."))
        .supportedFamilies([
            .accessoryCircular,
            .accessoryCorner
        ])
    }
}

/// Maps the resolved band (shared `HealthScoreGlance.signalBand`, tested in
/// `HealthLogTests`) onto the score rings' band colour. No server band → neutral.
enum WatchHealthScoreSignal {
    static func color(for glance: WatchSnapshot.HealthScoreGlance) -> Color {
        // The score rings' band scale, as in the app: neutral without a band.
        HLScoreBandPalette.arc(for: .resolve(serverBand: glance.signalBand, hasValue: true))
    }
}

private struct HealthScoreComplicationView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    let glance: WatchSnapshot.HealthScoreGlance?

    /// The band rides on the gauge tint, which tinted faces drop; there the
    /// symbol under the gauge takes over and states the band by shape.
    private var bandSymbol: String {
        WidgetTint(renderingMode).keepsStatusColor
            ? "heart.fill"
            : WidgetTintPolicy.healthScoreBandSymbol(band: glance?.signalBand)
    }

    /// Clamped 0…1 ring fraction. Absent score → empty ring (0).
    private var fraction: Double {
        glance?.fraction ?? 0
    }

    /// The centre value text: the 0…100 score or an em-dash when absent. The
    /// glance score is already clamped 0…100 on construction (finite by type).
    private var valueText: String {
        guard let score = glance?.score else { return WatchComplicationFormat.emDash }
        return "\(score)"
    }

    private var tint: Color {
        guard let glance else { return LAColor.textSecondary }
        return WatchHealthScoreSignal.color(for: glance)
    }

    var body: some View {
        switch family {
        case .accessoryCorner:
            corner
        default:
            circular
        }
    }

    private var circular: some View {
        Gauge(value: fraction) {
            Image(systemName: bandSymbol)
                .widgetLayer(.statusSymbol, in: .watchHealthScore)
        } currentValueLabel: {
            Text(valueText)
                .widgetLayer(.primaryValue, in: .watchHealthScore)
        }
        .gaugeStyle(.accessoryCircular)
        .tint(tint)
    }

    /// Where the hues are dropped, the band's shape stands before the number,
    /// since the corner gauge carried it only in its tint.
    private var corner: some View {
        HStack(spacing: WidgetMetrics.valueUnitSpacing) {
            if !WidgetTint(renderingMode).keepsStatusColor {
                Image(systemName: WidgetTintPolicy.healthScoreBandSymbol(band: glance?.signalBand))
                    .widgetLayer(.statusSymbol, in: .watchHealthScore)
            }
            Text(valueText)
        }
        .font(.title2)
        .widgetLabel {
            Gauge(value: fraction) {
                Text(verbatim: "")
            }
            .tint(tint)
            .widgetLayer(.ringProgress, in: .watchHealthScore)
        }
    }
}

// MARK: - Latest measurement

struct LatestMeasurementEntry: TimelineEntry {
    let date: Date
    let measurement: WatchSnapshot.LatestMeasurement?
}

struct LatestMeasurementProvider: TimelineProvider {
    func placeholder(in _: Context) -> LatestMeasurementEntry {
        LatestMeasurementEntry(date: Date(), measurement: nil)
    }

    func getSnapshot(in _: Context, completion: @escaping (LatestMeasurementEntry) -> Void) {
        completion(LatestMeasurementEntry(date: Date(), measurement: WatchSnapshotStore().read()?.latestMeasurement))
    }

    func getTimeline(in _: Context, completion: @escaping (Timeline<LatestMeasurementEntry>) -> Void) {
        let measurement = WatchSnapshotStore().read()?.latestMeasurement
        let entry = LatestMeasurementEntry(date: Date(), measurement: measurement)
        let next = Date().addingTimeInterval(15 * 60)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

struct LatestMeasurementComplication: Widget {
    let kind = "dev.healthlog.app.watch.latestMeasurement"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: LatestMeasurementProvider()) { entry in
            LatestMeasurementComplicationView(measurement: entry.measurement)
                .containerBackground(.clear, for: .widget)
                .widgetURL(WatchComplicationDeepLink.measurement)
        }
        .configurationDisplayName(LocalizedStringResource("Latest measurement"))
        .description(LocalizedStringResource("Your most recent measurement reading."))
        .supportedFamilies([
            .accessoryCircular,
            .accessoryRectangular
        ])
    }
}

private struct LatestMeasurementComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let measurement: WatchSnapshot.LatestMeasurement?

    /// The pre-formatted value (already em-dash for a non-finite reading
    /// phone-side), or an em-dash when no measurement has loaded.
    private var valueText: String {
        measurement?.formattedValue ?? WatchComplicationFormat.emDash
    }

    private var symbol: String {
        measurement?.symbol ?? "waveform.path.ecg"
    }

    var body: some View {
        switch family {
        case .accessoryRectangular:
            rectangular
        default:
            circular
        }
    }

    private var circular: some View {
        VStack(spacing: 0) {
            Image(systemName: symbol)
                .font(.caption2)
                .widgetLayer(.statusSymbol, in: .watchLatestMeasurement)
            Text(valueText)
                .font(.system(.headline, design: .rounded))
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .widgetLayer(.primaryValue, in: .watchLatestMeasurement)
        }
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: WidgetMetrics.lineSpacing) {
            if let measurement {
                Label {
                    Text(measurement.title).font(.headline).lineLimit(1)
                } icon: {
                    Image(systemName: measurement.symbol)
                        .widgetLayer(.statusSymbol, in: .watchLatestMeasurement)
                }
                HStack(alignment: .firstTextBaseline, spacing: WidgetMetrics.valueUnitSpacing) {
                    Text(measurement.formattedValue)
                        .font(.system(.body, design: .rounded))
                        .widgetLayer(.primaryValue, in: .watchLatestMeasurement)
                    if !measurement.unit.isEmpty {
                        Text(measurement.unit)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(measurement.recordedAt, format: .relative(presentation: .named))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Label("No measurements yet", systemImage: "waveform.path.ecg")
                    .font(.headline)
            }
        }
    }
}
