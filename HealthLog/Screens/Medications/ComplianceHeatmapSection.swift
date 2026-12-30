import SwiftUI
import UIKit

/// Adherence of all medications as a calendar of days on ``HLHeatmapGrid``,
/// under its heading and mean; the host supplies the card around it.
///
/// **Presence.** Nothing is drawn below ``minHistoryDays`` of recorded doses
/// (REG-4): a grid that is mostly empty reads as a broken chart. A window with
/// doses but none taken shows one quiet line instead of a wall of dots.
///
/// **Window (#13).** 4, 8, 12 or 26 weeks from Settings, Appearance
/// (`SettingsStore.complianceHeatmapWeeks`), read live, so a pick re-lays the
/// grid on the spot. The store always holds the largest pick
/// (`MedicationsStore.complianceDaysWindow`).
struct ComplianceHeatmapSection: View {
    let days: [ComplianceDay]
    /// v0.11 (AUDIT-FINAL §H4) — heatmap affordance parity with the mood
    /// twin: a data-bearing cell tap opens that day. `nil` (the default) keeps
    /// the cells inert where no host wires a destination (e.g. the per-medication
    /// detail reuse), so we never present a dead tap target.
    var onSelectDay: ((ComplianceDay) -> Void)?

    /// Off where a section header above the card says it (``titleKey(_:)``);
    /// the share stays.
    let showsTitle: Bool

    init(days: [ComplianceDay], showsTitle: Bool = true, onSelectDay: ((ComplianceDay) -> Void)? = nil) {
        self.days = days
        self.showsTitle = showsTitle
        self.onSelectDay = onSelectDay
    }

    /// #275 — with Differentiate Without Color on, each cell carries the
    /// shape of its state (filled, dashed, cross) on top of the hue.
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    /// **Live window-length pref.** Optional so previews / render
    /// harnesses without the app environment fall back to the 12-week
    /// REG-4 default instead of crashing on a missing observable.
    @Environment(SettingsStore.self) private var settingsStore: SettingsStore?

    /// The operator-picked window (Settings → Erscheinungsbild). Resolved
    /// per body pass so the `@Observable` read re-renders the grid live.
    private var windowOption: ComplianceHeatmapWeeks {
        settingsStore?.complianceHeatmapWeeks ?? .twelve
    }

    /// Number of week columns currently drawn.
    private var weeks: Int {
        windowOption.rawValue
    }

    /// How far back the first recorded dose has to lie before the grid shows:
    /// a whole quarter, the maintainer's rule for adherence (REG-4). Mood
    /// needs two weeks (`MoodHeatmapSection.minHistoryDays`); both go through
    /// ``HLHeatmapMetrics/hasEnoughHistory(oldest:minimumDays:now:calendar:)``.
    nonisolated static let minHistoryDays = 90

    /// The weekday of the top row: Monday as always, or from server 1.51 the
    /// account's first day of the week (``HLWeekStart``). Display only; the
    /// schedules themselves never read it.
    private var firstWeekday: Int {
        HLWeekStart.observedDisplayFirstWeekday(fallback: 2)
    }

    var body: some View {
        if !hasEnoughHistory {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: HLSpace.sm) {
                HStack(alignment: .firstTextBaseline) {
                    // The head in the size of every card head (Z4); the host
                    // supplies the card around it.
                    if showsTitle {
                        Text(Self.titleKey(windowOption))
                            .font(HLRowTitle.font)
                            .foregroundStyle(HLText.primary)
                            .hlHeadingLine()
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                    }
                    Text(rateLabel)
                        .hlText(.rowSubtitle)
                        .monospacedDigit()
                }

                Group {
                    if Self.hasNoDoses(shownDays) {
                        HLEmptyNote(Text(String(
                            localized: "Once you log medications and acknowledge reminders, your \(weeks)-week compliance history appears here."
                        )))
                    } else {
                        HLHeatmapGrid(weeks: weeks, firstWeekday: firstWeekday) { row, column in
                            cell(forRow: row, column: column)
                        }
                    }
                }
                if !Self.hasNoDoses(shownDays) {
                    legend
                }
            }
        }
    }

    /// Localized section title for the active window pick. The four
    /// fixed keys (instead of one format key) keep the xcstrings entries
    /// hand-translatable per length and reuse the pre-existing 4/8/12 keys.
    static func titleKey(_ window: ComplianceHeatmapWeeks) -> LocalizedStringKey {
        switch window {
        case .four: "Compliance — 4 weeks"
        case .eight: "Compliance — 8 weeks"
        case .twelve: "Compliance — 12 weeks"
        case .twentySix: "Compliance — 26 weeks"
        }
    }

    /// True when the user has ≥ 90 days of compliance history.
    /// Derived from the oldest **data-bearing** `ComplianceDay` in the
    /// store-supplied window; sidesteps an extra `MedicationsStore` accessor
    /// for the gate. Empty arrays fail the check (no history → hidden).
    private var hasEnoughHistory: Bool {
        Self.hasEnoughHistory(in: days, now: .now)
    }

    /// Pure variant of the gate, used by both the view-body check above
    /// and the unit-test seam. Surfacing the predicate as a static keeps
    /// the gate testable without exposing internal view state or pulling
    /// in a SwiftUI render harness for what is fundamentally date math.
    /// `nonisolated` because `View` conformance carries an implicit
    /// `@MainActor` — pure date math doesn't need it.
    ///
    /// **#13 tenure fix (2026-06-11).** The gate now anchors on the oldest
    /// day that actually CARRIES data (`scheduled > 0 || taken > 0`), not the
    /// oldest row in the array. Server v1.15.9 emits a zero bucket for EVERY
    /// day of the requested window, so the old `days.map(\.date).min()` read
    /// "window length", not "user tenure": with the 84-day window the gate
    /// could never pass (83 < 90 → heatmap permanently hidden on paired
    /// accounts), and with the new 182-day window it would have passed for
    /// brand-new users (REG-4's broken-chart vector). Anchoring on
    /// data-bearing days restores the documented "user tenure ≥ 90 d"
    /// semantics under both contracts.
    nonisolated static func hasEnoughHistory(in days: [ComplianceDay], now: Date) -> Bool {
        HLHeatmapMetrics.hasEnoughHistory(
            oldest: days.filter { $0.scheduled > 0 || $0.taken > 0 }.map(\.date).min(),
            minimumDays: minHistoryDays,
            now: now
        )
    }

    /// The days the grid draws. The store holds the largest window at all
    /// times; the mean and the empty line speak about the weeks the heading
    /// names, not about the days behind them.
    private var shownDays: [ComplianceDay] {
        Self.days(days, inWeeks: weeks, now: .now, timeZone: ProfileDay.timeZone, firstWeekday: firstWeekday)
    }

    /// The days from the grid's first cell up to today, matched by the
    /// account's day keys like ``day(forRow:column:weeks:in:now:timeZone:firstWeekday:)``.
    nonisolated static func days(
        _ days: [ComplianceDay],
        inWeeks weeks: Int,
        now: Date,
        timeZone: TimeZone,
        firstWeekday: Int = 2
    ) -> [ComplianceDay] {
        guard let first = HLHeatmapMetrics.date(
            row: 0,
            column: 0,
            weeks: weeks,
            now: now,
            calendar: ProfileDay.calendar(in: timeZone),
            firstWeekday: firstWeekday
        ) else { return days }
        // `YYYY-MM-DD` keys sort like their days.
        let shown = ProfileDay.key(for: first, timeZone: timeZone) ... ProfileDay.key(for: now, timeZone: timeZone)
        return days.filter { shown.contains(ProfileDay.key(ofAnchor: $0.date)) }
    }

    /// True when no shown day had a dose. Weeks of missed doses are a history
    /// and keep their grid, or the card would say there is none yet beside
    /// "0 %".
    nonisolated static func hasNoDoses(_ days: [ComplianceDay]) -> Bool {
        !days.contains { $0.scheduled > 0 || $0.taken > 0 }
    }

    @ViewBuilder
    private func cell(forRow row: Int, column: Int) -> some View {
        let day = day(forRow: row, column: column)
        let status = ComplianceStatusPalette.status(for: day)
        let circle = Group {
            if status == .none {
                HLHeatmapEmptyMark()
            } else {
                ComplianceStatusMark(status: status, showsShape: differentiateWithoutColor)
            }
        }
        .accessibilityLabel(accessibilityLabel(for: day))
        // §H4 — only days WITH scheduled doses are tappable (a no-schedule /
        // out-of-window slot has nothing to open), mirroring the mood twin's
        // "entry-bearing cells only" rule so empty cells stay out of the
        // VoiceOver action set.
        if let day, day.scheduled > 0, let onSelectDay {
            Button { onSelectDay(day) } label: { circle }
                .buttonStyle(.hlRow)
                .accessibilityHint(Text("Double-tap to open"))
        } else {
            circle
        }
    }

    /// Returns the `ComplianceDay` corresponding to the given (row, column)
    /// in the `weeks`×7 grid, or `nil` when the slot falls outside the
    /// available data window. Today is anchored at the rightmost column on
    /// whichever row matches today's weekday; column 0 is `weeks-1` weeks
    /// ago, column `weeks-1` is this week.
    private func day(forRow row: Int, column: Int) -> ComplianceDay? {
        Self.day(
            forRow: row,
            column: column,
            weeks: weeks,
            in: days,
            now: .now,
            timeZone: ProfileDay.timeZone,
            firstWeekday: firstWeekday
        )
    }

    /// **The cell's day is a day in the ACCOUNT's zone, matched by
    /// key.** Pure so the matching is testable without a render pass.
    ///
    /// `ComplianceDay.date` is a server `YYYY-MM-DD` decoded as UTC midnight
    /// (`JSONDecoder.hlDefault`) — an anchor for a calendar date, not an
    /// instant. The old match (`Calendar.current.isDate(_:inSameDayAs:)`) read
    /// that anchor as a moment on the device: everywhere west of UTC UTC
    /// midnight is still the previous evening, so every cell showed the day
    /// before it. The grid now lays its days out in the profile zone (the zone
    /// the server buckets compliance in) and compares `YYYY-MM-DD` keys, the
    /// anchor read back in UTC.
    nonisolated static func day(
        forRow row: Int,
        column: Int,
        weeks: Int,
        in days: [ComplianceDay],
        now: Date,
        timeZone: TimeZone,
        firstWeekday: Int = 2
    ) -> ComplianceDay? {
        guard let cellDate = HLHeatmapMetrics.date(
            row: row,
            column: column,
            weeks: weeks,
            now: now,
            calendar: ProfileDay.calendar(in: timeZone),
            firstWeekday: firstWeekday
        ) else { return nil }
        let cellKey = ProfileDay.key(for: cellDate, timeZone: timeZone)
        return days.first { ProfileDay.key(ofAnchor: $0.date) == cellKey }
    }

    private func accessibilityLabel(for day: ComplianceDay?) -> Text {
        guard let day else { return Text("") }
        // Surface the green/yellow/red STATUS word alongside
        // the percentage so VoiceOver + colour-blind users get the same
        // taken / partial / missed read the recoloured fill encodes, not
        // just the hue.
        // Was a raw interpolated string with a
        // hardcoded English "percent" (+ ": "/", " separators) that had no
        // catalog key, so German VoiceOver read "80 percent". Route through a
        // localized key so the whole label translates.
        let percent = HLNumberFormat.percentValue(ofFraction: day.rate)
        return Text("med.heatmap.a11y.cell \(formatted(day.date)) \(percent) \(Self.statusWord(for: day))")
    }

    /// Localised status descriptor matching the `ComplianceStatusPalette`
    /// fill: full → "taken", partial → "partially taken", none → "missed".
    /// No-schedule days collapse to the empty descriptor.
    private static func statusWord(for day: ComplianceDay) -> String {
        guard day.scheduled > 0 else { return String(localized: "med.heatmap.status.none") }
        if day.taken >= day.scheduled {
            return String(localized: "med.heatmap.status.taken")
        }
        if day.taken == 0 {
            return String(localized: "med.heatmap.status.missed")
        }
        return String(localized: "med.heatmap.status.partial")
    }

    /// #275: the three states the cells paint, as the app's one legend.
    /// The cells speak their own state to VoiceOver.
    private var legend: some View {
        HLChartLegend(ComplianceStatusPalette.legendStatuses.map { status in
            .init(
                .drawn(ComplianceStatusMark(status: status, showsShape: differentiateWithoutColor, side: HLHeatmapMetrics.legendSide)),
                Text(ComplianceStatusPalette.legendLabel(for: status))
            )
        })
        .padding(.top, HLSpace.xxs)
        .accessibilityHidden(true)
    }

    /// The mean over the days that scheduled a dose; a day without one
    /// carries no adherence and must not dilute it.
    nonisolated static func meanRate(_ days: [ComplianceDay]) -> Double? {
        let scheduledRates = days.compactMap(\.scheduledRate)
        guard !scheduledRates.isEmpty else { return nil }
        return scheduledRates.reduce(0, +) / Double(scheduledRates.count)
    }

    private var rateLabel: String {
        guard let avg = Self.meanRate(shownDays) else { return "" }
        // Rounded (was truncated) and with the locale's percent sign (was a
        // glued "80%" in German too).
        return "\(HLNumberFormat.percent(fraction: avg)) Ø"
    }

    /// `date` is a UTC-midnight day anchor; format it in UTC so the
    /// VoiceOver label names the same day the cell stands for.
    private func formatted(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(timeZone: ProfileDay.utcCalendar.timeZone).day().month())
    }
}

/// Status-color palette for the compliance heatmap, scoped to this
/// section. **v0.8.3 W-B status-recolor (supersedes the v0.8.2 W3a
/// monochrome ramp for THIS surface — operator decision):** the GitHub
/// density ramp's monochrome `statusOK`-opacity steps are replaced with
/// the app's green/yellow/red STATUS semantics so the aggregate heatmap
/// reads coherently with the per-medication 90-day `VerlaufGlyphTrack`
/// adherence track (taken / late / missed) the operator now reaches by
/// tapping a card's compliance value.
///
/// **Why status colours over a density ramp:** the aggregate heatmap's
/// per-day `ComplianceDay` carries only `scheduled` + `taken` (the
/// `/api/medications/intake?scope=compliance` endpoint emits no
/// on-time/late split — that granularity lives on the per-medication
/// `/[id]/compliance` `dailyCompliance` bucket the detail screen reads).
/// So this surface derives a **per-day worst-status-wins** read from the
/// taken/scheduled ratio:
///
///   - `scheduled == 0` (or no data)  → neutral/empty (inert no-data day)
///   - `taken >= scheduled` (rate 1)  → green  (`HLColor.statusOK`)  — all due doses taken
///   - `0 < taken < scheduled`        → yellow (`HLColor.statusWarn`) — at least one slot missed
///   - `scheduled > 0 && taken == 0`  → red    (`HLColor.statusBad`)  — every due dose missed
///
/// Worst-status-wins: a single missed slot on a multi-dose day drags the
/// day to yellow; a fully-missed day reads red. This mirrors the detail
/// track's red > yellow > green aggregation so both surfaces tell the
/// same story at their respective granularities.
enum ComplianceStatusPalette {
    /// Per-day worst-status-wins adherence read, derived purely from the
    /// `taken`/`scheduled` ratio so it is unit-testable without a SwiftUI
    /// render harness. Mirrors the detail track's red > yellow > green
    /// aggregation at the coarser aggregate-heatmap granularity.
    enum Status: Equatable {
        /// No scheduled doses that day (or slot outside the data window).
        case none
        /// All due doses taken.
        case taken
        /// At least one — but not all — due doses missed.
        case partial
        /// Every due dose missed.
        case missed
    }

    /// Pure mapping seam. `nil` (slot outside the data window) and
    /// no-schedule days (`scheduled == 0`) collapse to `.none`.
    static func status(for day: ComplianceDay?) -> Status {
        guard let day, day.scheduled > 0 else { return .none }
        if day.taken >= day.scheduled { return .taken }
        if day.taken == 0 { return .missed }
        return .partial
    }

    /// Returns the status fill for a given day. `.none` collapses to the
    /// inert neutral baseline so empty grid slots read as "no data," not
    /// as a false "all good" green.
    static func color(for day: ComplianceDay?) -> Color {
        color(for: status(for: day))
    }

    static func color(for status: Status) -> Color {
        switch status {
        case .none: neutral
        case .taken: HLColor.statusOK
        case .partial: HLColor.statusWarn
        case .missed: HLColor.statusBad
        }
    }

    /// Inert no-data baseline (faint neutral) for slots outside the data
    /// window or days with no scheduled doses. Matches the prior
    /// level-0 monochrome baseline so empty cells stay visually quiet.
    static let neutral = HLHeatmapMetrics.emptyFill
}
