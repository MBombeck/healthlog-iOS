import SwiftUI

/// **The one card of the latest reading, at the head of every page that shows
/// a series** (#266): the number in the hero role with its unit small and
/// quiet beside it, what stands to it (the change, the range verdict) at the
/// top right, and under it when the reading was taken. What only one page
/// knows about the reading (the night's split, the reference range, the
/// sources of a nutrient) follows below in the same card.
///
/// The blood pressure page is the reference. Its strip (`HeroStrip`), the lab
/// reading (`LabReadingHero`), an own metric, a nutrient and the energy
/// balance are this card, so the figure has one size and one place on every
/// page. The date line is ``HLReadingHeroStyle/dateText(for:hasTime:now:calendar:defaults:)``,
/// with the time of day or for a whole day. Two pages say more on purpose: a
/// lab value names its age first, because it is often months old, and the
/// energy balance the days it covers. The heading stands above the card
/// (``HLSectionHeader``), never inside.
struct HLReadingHero<Status: View, Details: View>: View {
    /// The number as it is set, `nil` where the page has none.
    let number: String?
    let unit: String?
    let date: Text?
    /// The tile this number grew out of, on the page opened from it.
    let zoom: HLReadingHeroZoom?
    /// Names the figure for a UI test.
    let identifier: String?
    private let status: Status
    private let details: Details

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Beside a higher column the card grows to its end: the number keeps the
    /// top, the date and what belongs to it stand at the foot.
    @Environment(\.hlFillsColumn) private var fillsColumn

    init(
        number: String?,
        unit: String? = nil,
        date: Text? = nil,
        zoom: HLReadingHeroZoom? = nil,
        identifier: String? = nil,
        @ViewBuilder status: () -> Status = { EmptyView() },
        @ViewBuilder details: () -> Details = { EmptyView() }
    ) {
        self.number = number
        self.unit = unit
        self.date = date
        self.zoom = zoom
        self.identifier = identifier
        self.status = status()
        self.details = details()
    }

    var body: some View {
        HLCard {
            VStack(alignment: .leading, spacing: HLSpace.sm) {
                // The status is pinned to the top of the value's row, where
                // the card below carries its own. From the accessibility
                // sizes on it stands under the value: beside it one of the
                // two broke into single letters. `AnyLayout` keeps the
                // number's identity, and its zoom, across the switch.
                let stacked = HLReadingHeroStyle.stacksStatus(dynamicTypeSize)
                let row = stacked
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: HLSpace.xs))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: HLSpace.xs))
                row {
                    figure
                    if !stacked {
                        Spacer(minLength: HLSpace.xs)
                    }
                    status
                        .fixedSize()
                }
                .frame(maxHeight: fillsColumn ? .infinity : nil, alignment: .top)
                if let date {
                    date
                        .hlText(HLReadingHeroStyle.dateRole)
                }
                details
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Number and unit on one line and one baseline. The number shrinks
    /// before it would break inside itself ("12 / 8/9 / 3").
    private var figure: some View {
        HStack(alignment: .firstTextBaseline, spacing: HLSpace.xs) {
            Text(verbatim: number ?? HLValueFormat.placeholder)
                .hlText(HLReadingHeroStyle.numberRole)
                .lineLimit(1)
                .minimumScaleFactor(HLReadingHeroStyle.numberMinimumScaleFactor)
                .layoutPriority(1)
                .matchedTileGeometry(id: zoom?.id ?? "", in: zoom?.namespace)
            if number != nil, let unit, !unit.isEmpty {
                Text(verbatim: unit)
                    .hlText(HLReadingHeroStyle.unitRole)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        // Read together, "2,1 mg/L", as every value of the app.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(HLReadingHeroStyle.spoken(number: number, unit: unit).map { Text(verbatim: $0) } ?? Text("No data"))
        .accessibilityAddTraits(.isStaticText)
        .modifier(HLOptionalIdentifier(identifier: identifier))
    }
}

/// The tile a hero number grows out of.
struct HLReadingHeroZoom {
    let id: String
    let namespace: Namespace.ID
}

/// The hero's fixed parts, apart from the generic view so a test and a page
/// can name them.
enum HLReadingHeroStyle {
    nonisolated static let numberRole: HLTextRole = .heroValue
    nonisolated static let unitRole: HLTextRole = .valueUnit
    nonisolated static let dateRole: HLTextRole = .rowSubtitle

    /// How far the one-line number may shrink before it would wrap.
    nonisolated static let numberMinimumScaleFactor: CGFloat = 0.5

    /// From the accessibility sizes on, the status stands below the value.
    nonisolated static func stacksStatus(_ size: DynamicTypeSize) -> Bool {
        size.isAccessibilitySize
    }

    /// Weekday, day and time of a reading, the weekday in the case it takes
    /// inside a sentence ("zondag" in Dutch); `hasTime: false` for a value of
    /// a whole day. A reading of another year names its year, so an old value
    /// never passes for this year's. The order of the date and the 12- or
    /// 24-hour clock are the person's choice, as in the rows below the card.
    nonisolated static func dateText(
        for date: Date,
        hasTime: Bool = true,
        now: Date = .now,
        calendar: Calendar = .current,
        defaults: UserDefaults = .standard
    ) -> String {
        var format = Date.FormatStyle(
            locale: HLDateFormat.current(defaults: defaults).spelledDateTimeLocale(defaults: defaults),
            calendar: calendar,
            timeZone: calendar.timeZone,
            capitalizationContext: .middleOfSentence
        ).weekday(.wide).day().month()
        if hasTime { format = format.hour().minute() }
        return HLDateFormat.appendingYearIfNeeded(date, base: format, relativeTo: now, calendar: calendar)
    }

    /// Number and unit as VoiceOver says them, `nil` without a number.
    nonisolated static func spoken(number: String?, unit: String?) -> String? {
        guard let number else { return nil }
        guard let unit, !unit.isEmpty else { return number }
        return "\(number) \(unit)"
    }
}
