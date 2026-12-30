import SwiftUI
import WidgetKit

/// **"My rings"** (#379), grown out of the health score widget and still
/// placed under its identifier.
///
/// The person picks the rings and how they stand: side by side, one inside
/// the other, or one large ring with the others beside it. Numbers, bands and
/// names come out of the App Group snapshot the app writes; nothing is worked
/// out here and nothing is read from the network.
///
/// Without a choice the small size and the Lock Screen circle show the health
/// score alone, exactly as before; the sizes that came later start with the
/// rings of the Home row.
struct HealthScoreWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: WidgetKind.healthScore,
            intent: RingsWidgetIntent.self,
            provider: HealthScoreProvider()
        ) { entry in
            HealthScoreWidgetView(entry: entry)
                .containerBackground(LAColor.surface, for: .widget)
        }
        .configurationDisplayName(Text("widget.rings.title"))
        .description(Text("widget.rings.description"))
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular])
    }
}

// MARK: - Timeline entry + provider

struct HealthScoreEntry: TimelineEntry {
    let date: Date
    /// The health score as its own widget shows it.
    let glance: WidgetSnapshot.HealthScoreGlance?
    /// The rings to draw, the first one leading.
    var items: [WidgetRingItem] = []
    var look: WidgetRingLook = .sideBySide

    /// One ring, and it is the health score: the widget as it always was.
    var isHealthScoreAlone: Bool {
        items.isEmpty || items.map(\.kind) == [.health]
    }
}

/// Reads the App Group snapshot. The rings move when the app reads the
/// morning or the steps (app-driven reloads) and at midnight, when a value
/// of the day before stops being today's; that moment is a frame of its own.
struct HealthScoreProvider: AppIntentTimelineProvider {
    private let store: WidgetSnapshotStore

    init(store: WidgetSnapshotStore = WidgetSnapshotStore()) {
        self.store = store
    }

    func placeholder(in _: Context) -> HealthScoreEntry {
        HealthScoreEntry(date: .now, glance: nil)
    }

    /// None on iPhone and iPad, as in ``LatestMeasurementProvider``.
    func recommendations() -> [AppIntentRecommendation<RingsWidgetIntent>] {
        []
    }

    func snapshot(for configuration: RingsWidgetIntent, in context: Context) async -> HealthScoreEntry {
        entry(for: configuration, family: context.family, snapshot: store.read() ?? .placeholder, date: .now)
    }

    func timeline(for configuration: RingsWidgetIntent, in context: Context) async -> Timeline<HealthScoreEntry> {
        let now = Date.now
        let snapshot = store.read() ?? .placeholder
        let midnight = WidgetTimelinePolicy.complianceReload(after: now)
        return Timeline(
            entries: [now, midnight].map { entry(for: configuration, family: context.family, snapshot: snapshot, date: $0) },
            policy: .after(midnight)
        )
    }

    private func entry(
        for configuration: RingsWidgetIntent,
        family: WidgetFamily,
        snapshot: WidgetSnapshot,
        date: Date
    ) -> HealthScoreEntry {
        let look = configuration.look?.look ?? .sideBySide
        let size = Self.size(family)
        let modules = ModuleStateMirror()
        let words = WidgetRingWords.catalog
        let kinds = WidgetRingBoard.kinds(
            chosen: configuration.rings?.map(\.id) ?? [],
            startsWithOne: family == .accessoryCircular || (family == .systemSmall && look == .sideBySide),
            maximum: family == .accessoryCircular ? 1 : WidgetRingsView.maximum(size, look: look),
            snapshot: snapshot,
            isModuleOn: modules.isEnabled
        )
        return HealthScoreEntry(
            date: date,
            glance: snapshot.healthScore,
            items: kinds.map { WidgetRingBoard.item($0, snapshot: snapshot, words: words, now: date) },
            look: look
        )
    }

    static func size(_ family: WidgetFamily) -> WidgetRingsView.Size {
        switch family {
        case .systemMedium: .medium
        case .systemLarge: .large
        case .accessoryRectangular: .rectangle
        default: .small
        }
    }
}

// MARK: - Score band → ring tone and spoken word

enum HealthScoreSignal {
    /// The ring's tone: the server band in the score rings' scale, neutral
    /// without one (the app sets no thresholds).
    static func tone(band: String?) -> HLScoreRingTone {
        .resolve(serverBand: band, hasValue: true)
    }

    /// The band's word, the one every score ring speaks
    /// (``HLScoreBand/word(isLoad:)``: good, fair, low), or `nil` when the
    /// server sent no band. The widget keeps no words of its own. #115 B7
    /// removed the 67/34 numeric fallback, a verdict the server never made.
    static func word(band: String?) -> String? {
        tone(band: band).spokenWord()
    }

    /// The word painted under the number: none, as at every score ring
    /// (colour and number say the band; `docs/ui-standards.md`, "Score
    /// rings"). The one line to take back: return `word(band: band)`.
    static func caption(band _: String?) -> String? {
        nil
    }

    /// What VoiceOver reads for the ring: the number, then the band's word
    /// ("78, gut"), which is spoken and not painted.
    static func spokenScore(_ score: Int, band: String?) -> String {
        word(band: band).map { "\(score), \($0)" } ?? "\(score)"
    }
}

// MARK: - Views

private struct HealthScoreWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    let entry: HealthScoreEntry

    var body: some View {
        switch family {
        case .accessoryCircular:
            if entry.isHealthScoreAlone { accessoryCircular } else { ringCircular }
        case .systemSmall where entry.isHealthScoreAlone:
            homeSmall
        default:
            rings
        }
    }

    /// The chosen rings. Medium and large open each ring's own page, the
    /// other sizes know one tap and open the first ring's.
    private var rings: some View {
        let isWide = family == .systemMedium || family == .systemLarge
        return WidgetRingsView(
            items: entry.items,
            look: entry.look,
            size: HealthScoreProvider.size(family),
            style: WidgetRingStyle(tint: WidgetTint(renderingMode), surface: .healthScore, opensPages: isWide)
        )
        .widgetURL(entry.items.first?.kind.link)
    }

    @ViewBuilder
    private var ringCircular: some View {
        if let item = entry.items.first {
            WidgetSmallRing(content: WidgetRingContent(item), surface: .healthScore)
                .widgetURL(item.kind.link)
        }
    }

    private var homeSmall: some View {
        VStack(spacing: WidgetMetrics.ringStackSpacing) {
            WidgetHeader(
                title: Text("widget.health_score.header"),
                symbol: "heart.text.square.fill",
                surface: .healthScore
            )
            .frame(maxWidth: .infinity, alignment: .leading)

            if let glance = entry.glance {
                WidgetRing(
                    progress: glance.fraction,
                    value: "\(glance.score)",
                    caption: HealthScoreSignal.caption(band: glance.band),
                    surface: .healthScore,
                    scoreTone: HealthScoreSignal.tone(band: glance.band)
                )
                .accessibilityLabel(Text(verbatim: HealthScoreSignal.spokenScore(glance.score, band: glance.band)))
                .privacySensitive()
                // v1.35.0 — the Home widget is the number and nothing
                // else, so it carries the provenance mark: a chosen composition
                // is not the default one, and a widget that said nothing would
                // let a 82 out of five pillars read like a 82 out of eight.
                // Two words, under the ring, where the small family still has
                // room. The ring itself carries no word; its band is spoken.
                if glance.configured {
                    Text("widget.health_score.configured")
                        .font(.caption2)
                        .foregroundStyle(LAColor.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            } else {
                emptyRing
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .widgetURL(Self.insightsDeepLink)
    }

    /// The neutral empty ring shown before a score has loaded / on logout.
    private var emptyRing: some View {
        WidgetRing(
            progress: 0,
            value: HLScoreRingTone.trackOnlyMark,
            caption: String(localized: "widget.health_score.empty"),
            surface: .healthScore,
            scoreTone: .empty
        )
    }

    private var accessoryCircular: some View {
        WidgetSmallRing(
            content: .score(
                entry.glance?.score,
                band: entry.glance?.band,
                title: String(localized: "widget.health_score.header"),
                spoken: accessorySpoken
            ),
            surface: .healthScore
        )
    }

    /// The Lock Screen ring has room for a number and nothing else, so the
    /// "own selection" mark reaches it through VoiceOver only, where it still
    /// qualifies the number. The band's word follows the number, as in every
    /// ring's label.
    private var accessorySpoken: String {
        guard let glance = entry.glance else { return String(localized: "widget.health_score.empty") }
        let spoken = HealthScoreSignal.spokenScore(glance.score, band: glance.band)
        return glance.configured ? "\(spoken). \(String(localized: "widget.health_score.configured"))" : spoken
    }

    /// Deep link the whole-tile tap opens: the in-app Insights OVERVIEW surface
    /// where the full Personal Health Score lives. The score is a composite, not
    /// a single chartable `MetricKind`, so this deliberately lands on the
    /// Insights root (`.insights(metric: nil)` → pager index 0) rather than a
    /// per-metric page.
    private static let insightsDeepLink = URL(string: InsightsLatestMeasurementDeepLink.rootURLString)
}

extension WidgetRingContent {
    /// Any chosen ring in the Lock Screen circle.
    init(_ item: WidgetRingItem) {
        self.init(
            symbol: item.symbol,
            bandSymbol: item.bandSymbol,
            value: item.value ?? Self.missing,
            fraction: item.fraction,
            tone: item.tone,
            spoken: item.spoken
        )
    }
}
