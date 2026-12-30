import SwiftUI
import WidgetKit

// The measurement widget's views live in the shared folder so the app target
// can render them for the check that draws every family.

struct LatestMeasurementEntry: TimelineEntry {
    let date: Date
    let resolved: WidgetMetricSelection.Resolved
    /// The title of a picked metric that has no reading yet, for the empty line.
    let pickedTitle: String?
    /// The clock the app writes times with (``HLTimeFormat``).
    let timeFormatRaw: String
    /// What the person picked (``WidgetValueChoice``), `nil` for "last
    /// recorded".
    var choice: String?
    /// The symbol of a picked metric that has no reading.
    var pickedSymbol: String?
    var look = WidgetValueLook.automatic
    var tap = WidgetValueTap.view
    /// The general word for a metric whose name is the person's own.
    var generalTitle: String?
    /// The words of a picked metric without a reading, for the small blocks.
    var emptyText: String?
    /// The metric belongs to a module that is switched off: no value then.
    var isModuleOff = false

    /// Where a tap on the widget leads.
    var link: URL? {
        WidgetValueLink.url(choice: choice, shown: latest?.kindRaw, tap: tap)
    }

    var latest: WidgetSnapshot.LatestMeasurement? {
        resolved.reading
    }

    init(date: Date, latest: WidgetSnapshot.LatestMeasurement?) {
        self.init(
            date: date,
            resolved: WidgetMetricSelection.Resolved(reading: latest, trend: [], followsLatest: true),
            pickedTitle: nil
        )
    }

    init(date: Date, resolved: WidgetMetricSelection.Resolved, pickedTitle: String?, timeFormatRaw: String = "AUTO") {
        self.timeFormatRaw = timeFormatRaw
        self.date = date
        self.resolved = resolved
        self.pickedTitle = pickedTitle
    }
}

extension LatestMeasurementEntry {
    /// The reading as the Lock Screen blocks show it, at the entry's time.
    var accessoryContent: WidgetReadingContent? {
        latest.map {
            let format = HLTimeFormat(rawValue: timeFormatRaw) ?? .auto
            var content = WidgetReadingContent(
                kindRaw: $0.kindRaw, title: $0.title, symbol: $0.symbol, value: $0.formattedValue, unit: $0.unit,
                taken: WidgetReadingAge.text(for: $0.recordedAt, now: date) { format.formatTime($0) }
            )
            content.day = WidgetReadingAge.earlierDay(for: $0.recordedAt, now: date)
            content.shortDay = WidgetReadingAge.shortDay(for: $0.recordedAt, now: date)
            content.circleDay = WidgetReadingAge.circleDay(for: $0.recordedAt, now: date)
            content.generalTitle = generalTitle
            content.symbolIsValue = $0.kindRaw == WidgetValueChoice.mood
            return content
        }
    }

    /// What the blocks say without a reading: the picked metric by name, or
    /// that there is none at all.
    var accessoryEmpty: WidgetReadingEmpty {
        guard let pickedTitle, let emptyText else {
            return WidgetReadingEmpty(text: String(localized: "widget.latest_measurement.empty"))
        }
        return WidgetReadingEmpty(
            text: emptyText, title: pickedTitle, symbol: pickedSymbol ?? WidgetValueChoice.emptySymbol, generalTitle: generalTitle
        )
    }
}

/// The title row every Home Screen widget starts with.
struct WidgetHeader: View {
    /// Steps with the tile: the small tiles keep the quiet caption, the wide
    /// ones read from further away.
    enum Size {
        case regular, medium, large

        var titleFont: Font {
            switch self {
            case .regular: .caption2.weight(.semibold)
            case .medium: .footnote.weight(.semibold)
            case .large: .title3.weight(.semibold)
            }
        }

        var iconFont: Font {
            switch self {
            case .regular: .caption2
            case .medium: .footnote
            case .large: .title3
            }
        }
    }

    let title: Text
    let symbol: String
    let surface: WidgetSurface
    var size: Size = .regular

    var body: some View {
        Label {
            title
                .font(size.titleFont)
                .foregroundStyle(size == .large ? LAColor.text : LAColor.textSecondary)
                .lineLimit(1)
        } icon: {
            Image(systemName: symbol)
                .font(size.iconFont)
                .foregroundStyle(LAColor.accent)
                .widgetLayer(.headerIcon, in: surface)
        }
        .labelStyle(.titleAndIcon)
    }
}

// MARK: - Views

struct LatestMeasurementWidgetView: View {
    @Environment(\.widgetFamily) private var environmentFamily
    @Environment(\.widgetRenderingMode) private var renderingMode
    @ScaledMetric(relativeTo: .largeTitle) private var extraLargeValueSize: CGFloat = 64
    let entry: LatestMeasurementEntry
    /// Set by the render check so every family can be drawn without a widget host.
    var familyOverride: WidgetFamily?
    var tintOverride: WidgetTint?

    init(entry: LatestMeasurementEntry, familyOverride: WidgetFamily? = nil, tintOverride: WidgetTint? = nil) {
        self.entry = entry
        self.familyOverride = familyOverride
        self.tintOverride = tintOverride
    }

    private var family: WidgetFamily {
        familyOverride ?? environmentFamily
    }

    private var tint: WidgetTint {
        tintOverride ?? WidgetTint(renderingMode)
    }

    private func drawsTrend(in trendFamily: WidgetMetricSelection.TrendFamily) -> Bool {
        WidgetMetricSelection.drawsTrend(in: trendFamily, resolved: entry.resolved, look: entry.look)
    }

    var body: some View {
        switch family {
        case .accessoryInline:
            accessory(.inline)
        case .accessoryRectangular:
            accessory(.rectangular)
        case .accessoryCircular:
            accessory(.circular)
        case .systemMedium where showsValueAlone:
            centered(header: .medium, valueScale: 0.75, unitFont: .title3, timeFont: .caption)
        case .systemLarge where showsValueAlone:
            centered(header: .medium, valueScale: 1, unitFont: .title2, timeFont: .subheadline)
        case .systemMedium:
            homeWide(large: false)
        case .systemExtraLarge:
            homeWide(large: true)
        case .systemLarge:
            homeLarge
        default:
            homeSmall
        }
    }

    // MARK: Home-screen

    /// The person asked for the value without its trend: it takes the middle
    /// of the wide sizes instead of leaving the trend's place empty.
    private var showsValueAlone: Bool {
        entry.look == .valueOnly && entry.latest != nil
    }

    private var homeSmall: some View {
        VStack(alignment: .leading, spacing: WidgetMetrics.stackSpacing) {
            header()
            Spacer(minLength: 0)
            if let latest = entry.latest {
                valueLine(latest)
                if drawsTrend(in: .small) {
                    WidgetSparkline(trend: entry.resolved.trend, tint: tint)
                        .frame(height: 26)
                }
                Text(relativeLine(latest))
                    .font(.caption2)
                    .foregroundStyle(LAColor.textSecondary)
                    .lineLimit(1)
            } else {
                emptyText(font: .subheadline, lines: 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(entry.link)
    }

    /// The large tile (iPad home screen and iPhone): the same single reading as
    /// the small one, given the room. Nothing is added that the snapshot does
    /// not hold; the value just reads from across the table.
    private var homeLarge: some View {
        VStack(alignment: .leading, spacing: WidgetMetrics.stackSpacing) {
            header()
            Spacer(minLength: 0)
            if let latest = entry.latest {
                valueLine(latest, valueFont: .largeTitle.weight(.semibold), unitFont: .title3)
                Text(relativeLine(latest))
                    .font(.subheadline)
                    .foregroundStyle(LAColor.textSecondary)
                    .lineLimit(1)
                if drawsTrend(in: .large) {
                    trendBlock(minHeight: 90)
                }
            } else {
                emptyText(font: .headline, lines: 3)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(entry.link)
    }

    /// The medium and extra-large tiles: the reading on the left, its trend
    /// taking the rest of the width. Without a trend the extra-large tile
    /// centres the reading in its own arrangement instead of stretching the
    /// medium one across the iPad.
    @ViewBuilder
    private func homeWide(large: Bool) -> some View {
        let trendFamily: WidgetMetricSelection.TrendFamily = large ? .extraLarge : .medium
        if large, !(entry.latest != nil && drawsTrend(in: trendFamily)) {
            extraLargeCentered
        } else {
            HStack(alignment: .center, spacing: WidgetMetrics.columnSpacing) {
                VStack(alignment: .leading, spacing: WidgetMetrics.stackSpacing) {
                    header(size: large ? .large : .medium)
                    Spacer(minLength: 0)
                    if let latest = entry.latest {
                        valueLine(
                            latest,
                            valueFont: large ? extraLargeFont(size: extraLargeValueSize) : .largeTitle.weight(.semibold),
                            unitFont: large ? .title3 : .callout
                        )
                        Text(relativeLine(latest))
                            .font(large ? .subheadline : .caption)
                            .foregroundStyle(LAColor.textSecondary)
                            .lineLimit(1)
                    } else {
                        emptyText(font: .subheadline, lines: 3)
                    }
                }
                .frame(maxWidth: large ? 260 : .infinity, maxHeight: .infinity, alignment: .topLeading)
                if entry.latest != nil, drawsTrend(in: trendFamily) {
                    trendBlock(minHeight: 60)
                        .frame(maxWidth: .infinity)
                }
            }
            .widgetURL(entry.link)
        }
    }

    /// The extra-large tile without a trend.
    private var extraLargeCentered: some View {
        centered(header: .large, valueScale: 1.25, unitFont: .title2, timeFont: .headline)
    }

    /// The title stays top left, the reading sits in the middle of the free
    /// area.
    private func centered(header size: WidgetHeader.Size, valueScale: CGFloat, unitFont: Font, timeFont: Font) -> some View {
        VStack(alignment: .leading, spacing: WidgetMetrics.stackSpacing) {
            header(size: size)
            Spacer(minLength: 0)
            VStack(spacing: WidgetMetrics.stackSpacing) {
                if let latest = entry.latest {
                    valueLine(latest, valueFont: extraLargeFont(size: extraLargeValueSize * valueScale), unitFont: unitFont)
                    Text(relativeLine(latest))
                        .font(timeFont)
                        .foregroundStyle(LAColor.textSecondary)
                        .lineLimit(1)
                } else {
                    emptyText(font: .title3, lines: 2)
                }
            }
            .frame(maxWidth: .infinity)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(entry.link)
    }

    /// The iPad tile outgrows the largest text style. The size is a scaled
    /// metric, so it still follows the person's text size setting.
    private func extraLargeFont(size: CGFloat) -> Font {
        // swiftlint:disable:next dynamic_type_bypass
        .system(size: size, weight: .semibold)
    }

    /// The trend with the dates it spans under it.
    private func trendBlock(minHeight: CGFloat) -> some View {
        VStack(spacing: WidgetMetrics.lineSpacing) {
            WidgetSparkline(trend: entry.resolved.trend, tint: tint, lineWidth: 2.5)
                .frame(minHeight: minHeight)
            if let first = entry.resolved.trend.first, let last = entry.resolved.trend.last {
                HStack {
                    Text(first.date, format: Date.FormatStyle(timeZone: .person).day().month(.abbreviated))
                    Spacer(minLength: 0)
                    Text(last.date, format: Date.FormatStyle(timeZone: .person).day().month(.abbreviated))
                }
                .environment(\.timeZone, .person)
                .font(.caption2)
                .foregroundStyle(LAColor.textSecondary)
                .lineLimit(1)
            }
        }
        .privacySensitive()
    }

    /// "Noch kein Wert für Gewicht" for a picked metric without a reading, the
    /// old line otherwise.
    private func emptyText(font: Font, lines: Int) -> some View {
        Group {
            if let title = entry.pickedTitle {
                Text("widget.metric.empty \(title)")
            } else {
                Text("widget.latest_measurement.empty")
            }
        }
        .font(font)
        .foregroundStyle(LAColor.textSecondary)
        .lineLimit(lines)
    }

    private func header(size: WidgetHeader.Size = .regular) -> some View {
        WidgetHeader(
            title: Text(entry.latest?.title ?? entry.pickedTitle ?? String(localized: "widget.latest_measurement.header")),
            // The mood's own face would tell it while the value is hidden.
            symbol: entry.choice == WidgetValueChoice.mood
                ? WidgetValueChoice.moodSymbol(4)
                : entry.latest?.symbol ?? entry.pickedSymbol ?? WidgetValueChoice.emptySymbol,
            surface: .latestMeasurement,
            size: size
        )
        .privacySensitive(entry.generalTitle != nil)
    }

    private func valueLine(
        _ latest: WidgetSnapshot.LatestMeasurement,
        valueFont: Font = .title.weight(.semibold),
        unitFont: Font = .caption
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: WidgetMetrics.valueUnitSpacing) {
            Text(latest.formattedValue)
                .font(valueFont)
                .foregroundStyle(LAColor.text)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .widgetLayer(.primaryValue, in: .latestMeasurement)
            if !latest.unit.isEmpty {
                Text(latest.unit)
                    .font(unitFont)
                    .foregroundStyle(LAColor.textSecondary)
            }
        }
        .privacySensitive()
    }

    // MARK: Lock-Screen accessories

    /// The shared reading block, the one the Watch draws too.
    private func accessory(_ form: WidgetReadingForm) -> some View {
        WidgetReadingBlock(
            content: entry.accessoryContent,
            empty: entry.accessoryEmpty,
            form: form,
            surface: .latestMeasurement
        ) {
            if drawsTrend(in: .accessoryRectangular) {
                WidgetSparkline(trend: entry.resolved.trend, tint: tint, lineWidth: 1.5)
                    .frame(width: WidgetMetrics.accessoryTrendWidth, height: WidgetMetrics.accessoryTrendHeight)
            }
        }
        .widgetURL(entry.link)
    }

    // MARK: Copy helpers

    /// "vor 2 Std." — relative time since the reading. Uses the system relative
    /// formatter so it localizes + abbreviates honestly. A stamp after now
    /// reads as now, never as a time still to come.
    private func relativeLine(_ latest: WidgetSnapshot.LatestMeasurement) -> String {
        latest.shownDate(now: .now).formatted(.relative(presentation: .named))
    }
}

/// The trend of a measurement widget: ``WidgetTrendLine`` with its own
/// VoiceOver sentence.
struct WidgetSparkline: View {
    let trend: [WidgetSnapshot.MetricGlance.TrendPoint]
    let tint: WidgetTint
    var lineWidth: CGFloat = 2
    var surface: WidgetSurface = .latestMeasurement

    var body: some View {
        WidgetTrendLine(points: trend.map { (at: $0.date, value: $0.value) }, lineWidth: lineWidth, surface: surface)
            .accessibilityElement()
            .accessibilityLabel(Text("widget.metric.trend.a11y \(trend.count)"))
    }
}
