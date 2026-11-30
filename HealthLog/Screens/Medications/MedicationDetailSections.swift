import SwiftUI

// Per-medication detail sections introduced by v0.6.1.2 Y4.
//
// Two sections born here:
//
//   - `ComplianceKPISection` — top-of-detail KPI tile that surfaces
//     the in-time compliance ratio over the trailing 30 days. The
//     metric counts every past-due scheduled intake; an event is
//     "in-time" when the recorded `takenAt` lands within ±30 min of
//     `scheduledFor`. Signal-colour thresholds route through the single
//     `ComplianceBand` source of truth: ≥70% graphite,
//     40-69% warn, <40% bad — the monochrome doctrine shared verbatim
//     with the Medikamente-tab card + the Insights medications page.
//
//   - `VerlaufGlyphTrack` — 14-day per-day glyph track that replaces
//     the X-salat compliance read in the intake history. Each day
//     compresses to a filled / dashed / outlined circle for on-time /
//     late / missed.
//
// The take/skip action lives on `MedicationCard` (Medikamente tab
// card stack) per operator brief 2026-05-23 — the detail screen
// stays a read-and-context surface; quick-mark sits inline on the
// card so the operator can mark from the list in one tap.
//
// Hosted as peers to `MedicationDetailScreen` so the host file stays
// under the SwiftLint file-length budget. The sections do not know
// anything about the screen layout — they take their inputs by
// parameter and emit pure presentation. The screen owns the data fetch
// + the store wiring.

// MARK: - Compliance KPI

struct ComplianceKPISection: View {
    /// The tile renders a paint STATE, not a bare
    /// summary: `.pending` paints an em-dash placeholder until the server
    /// round-trip settles (kills the 100→60→50 value-jump), `.server` paints
    /// the server's `compliance30` verbatim; `.unavailable` says the number is
    /// missing (#115 · 1.3 — no local estimate any more). `.notApplicable` and
    /// `.notTracked` draw no section.
    let state: MedicationDetailStore.ComplianceKPIState

    /// v0.8.5 WFIX-COMPLIANCE fix 1 — when non-nil the tile becomes a
    /// disclosure that reveals the `VerlaufGlyphTrack` history below it,
    /// and a leading chevron signals the affordance. `nil` keeps the tile
    /// a passive read (e.g. surfaces that don't host a history track).
    var isHistoryExpanded: Bool?
    var onToggleHistory: (() -> Void)?

    /// The tile opens the history behind its number only when there
    /// is a number. While the figure loads or cannot be read there is nothing
    /// behind the dash, so no chevron promises a fold-out.
    private var isTappable: Bool {
        onToggleHistory != nil && Self.discloses(state)
    }

    static func discloses(_ state: MedicationDetailStore.ComplianceKPIState) -> Bool {
        if case .server = state { return true }
        return false
    }

    /// A medication kept as a record has no adherence and no history to
    /// open: the section is then not there at all, as on the web's page.
    ///
    /// One without a schedule in HealthLog (`NO_LOCAL_SCHEDULE`: an Apple
    /// Health mirror without a local plan) keeps the section and says so in
    /// one line, the web's state for it ("not applicable, no local schedule
    /// is stored"). The server sends no `complianceDisplay` for either, and
    /// that is right; no figure is made up from other fields.
    static func hasContent(_ state: MedicationDetailStore.ComplianceKPIState) -> Bool {
        switch state {
        case .notTracked: false
        case .pending, .server, .unavailable, .notApplicable: true
        }
    }

    /// The heading names the window the number covers: the server's long
    /// window (#205, `complianceDisplay.longDays`), or the fixed 30 days of a
    /// server without the display block.
    static func headerTitle(_ state: MedicationDetailStore.ComplianceKPIState) -> String {
        if case let .server(adherence) = state, let days = adherence.windowDays {
            return String(localized: "med.compliance.section.header.days \(days)")
        }
        return String(localized: "med.compliance.section.header")
    }

    /// The sentence under the number. With the server's long window it says
    /// the misses the server counted (the web's Intake card):
    /// `complianceDisplay.long.missed` is always in the block, so there is
    /// no second wording for a block without it, only no sentence. "N of M
    /// taken" is left to a server that sends no display block at all for an
    /// applicable medication (`compliance30`, before 1.8.5).
    static func caption(_ adherence: MedicationDetailStore.ServerAdherence) -> String? {
        guard let days = adherence.windowDays else {
            return String(format: String(localized: "med.compliance.caption.taken"), adherence.taken, adherence.expected)
        }
        guard let missed = adherence.missed else { return nil }
        if missed == 0 { return String(localized: "med.compliance.missed.none \(days)") }
        return String(localized: "med.compliance.missed.some \(days) \(missed)")
    }

    var body: some View {
        if case .notApplicable = state {
            // No figure, no history: the heading without a window and the
            // one line that says why.
            HLSectionHeader("Compliance", rank: .area)
            HLCard {
                HLEmptyNote("med.compliance.notApplicable")
            }
            .accessibilityIdentifier("MedicationDetail.compliance.notApplicable")
        } else if Self.hasContent(state) {
            Group {
                // The server's window in the heading where it names one;
                // a heading stands on one line either way (HLHeadingLine).
                if case let .server(adherence) = state, adherence.windowDays != nil {
                    HLSectionHeader(verbatim: Self.headerTitle(state), rank: .area)
                } else {
                    HLSectionHeader("med.compliance.section.header", rank: .area)
                }
                HLCard {
                    VStack(alignment: .leading, spacing: HLSpace.xs) {
                        if isTappable {
                            Button {
                                onToggleHistory?()
                            } label: {
                                kpiRow
                            }
                            .hlPressable()
                            .accessibilityHint(Text(String(localized: "med.compliance.history_hint")))
                        } else {
                            kpiRow
                        }
                        // 1.0.3 (App Review 1.4.1) — the band that colours this
                        // number is a clinical convention, not a HealthLog
                        // invention. At the card's foot, outside the
                        // disclosure Button so VoiceOver (and a tap) reach it as
                        // its own control.
                        HLSourcesLink(topic: .medicationCompliance)
                    }
                }
            }
        }
    }

    /// The KPI row. Hosts the percentage + caption and, when the section is
    /// acting as a history disclosure, a trailing chevron that flips with the
    /// expanded state. The header already names the 30-day window.
    private var kpiRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: HLSpace.md) {
            VStack(alignment: .leading, spacing: HLSpace.xxs) {
                // The section's lead value in the tile face (Z3).
                Text(percentageLabel)
                    .hlText(.tileValue, status: bandColor)
                    .accessibilityLabel(Text(accessibilityLabel))
                if let captionLabel {
                    Text(captionLabel)
                        .hlText(.rowSubtitle)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: HLSpace.sm)
            if isTappable, let expanded = isHistoryExpanded {
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.hlIcon(HLIconSize.sm))
                    .foregroundStyle(HLText.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
    }

    /// The server figures backing the painted number — `nil` unless `.server`.
    private var adherence: MedicationDetailStore.ServerAdherence? {
        if case let .server(adherence) = state { return adherence }
        return nil
    }

    private var percentageLabel: String {
        guard let adherence else { return "—" }
        return HLNumberFormat.percent(adherence.rate)
    }

    /// "N of M taken" (the server's own denominator), or a
    /// sentence saying why there is no number.
    private var captionLabel: String? {
        switch state {
        case .pending:
            String(localized: "med.compliance.loading")
        case let .server(adherence):
            Self.caption(adherence)
        case .notApplicable, .notTracked:
            // Not drawn: a record has no section, and "not applicable" has
            // its own line instead of this row.
            nil
        case .unavailable:
            String(localized: "med.compliance.unavailable")
        }
    }

    /// Routed through the single `ComplianceBand` source of truth
    /// so the detail KPI agrees with the card + Insights bars at every boundary.
    /// The prior green-topped ramp (≥0.9 `statusOK` …) is retired: a med at 75 %
    /// no longer reads warn here while reading graphite elsewhere.
    /// The pending placeholder paints tertiary (no band).
    /// W-B187 coherence — the band derives from the SAME displayed integer
    /// (`summary.percentage`), not a re-rounded ratio. The text rounds half-away
    /// (`.rounded()`) while `band(forRatio:)` truncated (`.towardZero`), so at an
    /// x.5 ratio on a band boundary (e.g. 66.5 % → text "67 %", band on 66) the
    /// number and its colour could disagree by one band. Feeding the band the
    /// displayed integer makes that impossible — one rounded source of truth.
    private var bandColor: Color {
        guard let adherence else { return HLText.tertiary }
        return ComplianceBand.band(forPercent: adherence.rate).color
    }

    private var accessibilityLabel: String {
        guard let adherence else { return captionLabel ?? "" }
        if adherence.windowDays != nil {
            let percent = HLNumberFormat.percent(adherence.rate)
            return Self.caption(adherence).map { "\(percent), \($0)" } ?? percent
        }
        return String(
            format: String(localized: "med.compliance.a11y.taken"),
            adherence.rate,
            adherence.taken,
            adherence.expected
        )
    }
}

// MARK: - Verlauf glyph track

struct VerlaufGlyphTrack: View {
    /// Full glyph window the caller hydrates (oldest-first). The track
    /// shows only the trailing `collapsedDays` until the operator expands
    /// it — see the collapse note below.
    let glyphs: [MedicationDetailStore.VerlaufGlyph]

    /// v0.10 R5 — non-daily cadence (interval-weekly / weekday-set meds).
    /// When `true`, the off-day `.noSchedule` glyphs are dropped and the
    /// remaining due-day dots render as a single tight row regardless of
    /// count, so a weekly med shows ~13 dose-days instead of a 90-cell grid
    /// drowned in muted dashes. Shared `isWeeklyCadence` predicate
    /// (`MedicationSchedule`) keeps card + detail consistent.
    var isWeeklyCadence: Bool = false

    /// Above this many days a single row of dots
    /// becomes an unreadable hairline at iPhone width, so we switch to a
    /// 7-column weekday calendar grid. Short tracks (≤ this) keep the
    /// original single-row strip the operator already knows.
    private static let calendarThreshold = 21
    /// Calendar column count — one per weekday.
    private static let calendarColumns = 7

    /// v0.8.5 WFIX-COMPLIANCE fix 3 — default collapsed window.
    ///
    /// Operator on-device read: "der Verlauf ist mir viel zu lang" — the
    /// 90-day calendar grid dominated the detail screen the moment it
    /// opened. We now default to the **last 7 days** (a single tidy row of
    /// dots) and gate the full window behind a "Mehr"/"More" affordance.
    /// `glyphs` arrive oldest-first, so the trailing 7 = the suffix.
    /// `nonisolated` so the pure collapse seam below stays test-reachable
    /// without a SwiftUI render harness.
    nonisolated static let collapsedDays = 7

    /// v0.8.5 WFIX-COMPLIANCE fix 3 — `false` = trailing 7 days, `true` =
    /// the full hydrated window (≤ 90). Local-only, resets on every fresh
    /// open of the detail screen so the screen lands tidy each time.
    @State private var isExpanded = false
    /// QoL-A2 (Felt-craft #5) — gate the Mehr/Weniger expand on reduce-motion.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// v0.10 R5 — the glyph sequence the collapse/expand operates on. For a
    /// weekly cadence the off-day `.noSchedule` glyphs are dropped first so the
    /// trailing-N window counts *dose-days*, not calendar-days. Daily meds keep
    /// the full window (off-days don't occur for them anyway).
    private var sourceGlyphs: [MedicationDetailStore.VerlaufGlyph] {
        isWeeklyCadence ? glyphs.filter { $0 != .noSchedule } : glyphs
    }

    /// The slice currently rendered: trailing `collapsedDays` when
    /// collapsed, the full window when expanded. Oldest-first order is
    /// preserved either way so the calendar grid still fills correctly.
    private var visibleGlyphs: [MedicationDetailStore.VerlaufGlyph] {
        Self.visibleGlyphs(sourceGlyphs, isExpanded: isExpanded)
    }

    /// Pure collapse seam — used by the view body + the unit-test suite.
    /// `nonisolated` because `View` carries an implicit `@MainActor` the
    /// pure suffix math doesn't need.
    nonisolated static func visibleGlyphs(
        _ glyphs: [MedicationDetailStore.VerlaufGlyph],
        isExpanded: Bool
    ) -> [MedicationDetailStore.VerlaufGlyph] {
        if isExpanded || glyphs.count <= collapsedDays {
            return glyphs
        }
        return Array(glyphs.suffix(collapsedDays))
    }

    /// Whether the "Mehr"/"More" toggle should render at all — only when
    /// there is more history behind the collapsed window.
    private var canExpand: Bool {
        Self.canExpand(sourceGlyphs)
    }

    /// The heading names the window that is shown: a daily track folded to
    /// its last seven days does not say "90 days" over seven dots.
    nonisolated static func headerKey(isExpanded: Bool, canExpand: Bool, isWeeklyCadence: Bool) -> LocalizedStringKey {
        canExpand && !isExpanded && !isWeeklyCadence ? "Last 7 days" : "med.verlauf.section.header"
    }

    /// Pure toggle-visibility seam, exposed for the unit-test suite.
    nonisolated static func canExpand(_ glyphs: [MedicationDetailStore.VerlaufGlyph]) -> Bool {
        glyphs.count > collapsedDays
    }

    var body: some View {
        let shown = visibleGlyphs
        Group {
            HLSectionHeader(Self.headerKey(isExpanded: isExpanded, canExpand: canExpand, isWeeklyCadence: isWeeklyCadence), rank: .area)
            HLCard {
                VStack(alignment: .leading, spacing: HLSpace.md) {
                    if isWeeklyCadence {
                        // Due-days-only single row — the weekday calendar grid
                        // can't map columns to weekdays once off-days are
                        // dropped, so weekly meds always render the strip.
                        // N11 — "Letzter 1 Termin": the count picks its plural form.
                        Text(String(localized: "med.history.dueCount \(shown.count)"))
                            .hlText(.footnote)
                        singleRow(shown)
                    } else if shown.count > Self.calendarThreshold {
                        calendarGrid(shown)
                    } else {
                        singleRow(shown)
                    }

                    legend
                }
                .accessibilityLabel(Text(String(
                    format: String(localized: "med.verlauf.a11y"),
                    shown.count
                )))
            }
            // The unfolding link stands under the card, like "Advanced".
            if canExpand {
                expandToggle
            }
        }
    }

    /// Original at-a-glance strip — one dot per day, evenly stretched.
    /// Kept for the short (≤ `calendarThreshold`) window.
    private func singleRow(_ glyphs: [MedicationDetailStore.VerlaufGlyph]) -> some View {
        HStack(spacing: HLSpace.xs) {
            ForEach(Array(glyphs.enumerated()), id: \.offset) { _, glyph in
                GlyphDot(glyph: glyph)
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// 7-column weekday calendar for the full
    /// 90-day window. `glyphs` arrive oldest-first, so the grid fills
    /// left-to-right, top-to-bottom: each row is a week, the last row is
    /// the most recent days. Dots use a fixed compact size so a quarter
    /// of adherence fits without horizontal scrolling.
    private func calendarGrid(_ glyphs: [MedicationDetailStore.VerlaufGlyph]) -> some View {
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: HLSpace.xs),
            count: Self.calendarColumns
        )
        return LazyVGrid(columns: columns, alignment: .leading, spacing: HLSpace.xs) {
            ForEach(Array(glyphs.enumerated()), id: \.offset) { _, glyph in
                GlyphDot(glyph: glyph)
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// The "Mehr anzeigen" ⇄ "Weniger anzeigen" link: the centred text link
    /// every unfolding list in the app uses.
    private var expandToggle: some View {
        HLLinkButton(
            isExpanded ? "med.verlauf.history.show_less" : "med.verlauf.history.show_more",
            isExpanded: isExpanded
        ) {
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) {
                isExpanded.toggle()
            }
        }
    }

    private var legend: some View {
        HStack(spacing: HLSpace.md) {
            // v0.8.5 WFIX-COMPLIANCE fix 2 — the legend swatches inherit the
            // same green/yellow/red status tokens as the per-day circles so
            // the key reads in the same hue the operator now sees on the
            // dots, not the prior monochrome graphite.
            LegendEntry(systemName: "circle.fill", color: HLColor.statusOK, label: String(localized: "med.verlauf.legend.on_time"))
            LegendEntry(systemName: "circle.fill", color: HLColor.statusWarn, label: String(localized: "med.verlauf.legend.late"))
            LegendEntry(systemName: "circle.fill", color: HLColor.statusBad, label: String(localized: "med.verlauf.legend.missed"))
            Spacer()
        }
        .accessibilityHidden(true)
    }

    /// v0.8.5 WFIX-COMPLIANCE fix 2 — pure glyph → status-colour seam.
    /// Green = on-time, yellow = late, red = missed; no-schedule off-days
    /// stay a muted neutral so they read as inert, not false-green. Exposed
    /// for the unit-test suite so the green/yellow/red mapping is asserted
    /// without a render harness. `nonisolated` because `View` carries an
    /// implicit `@MainActor` the pure switch doesn't need. Mirrors
    /// `ComplianceStatusPalette.color` (heatmap squares) so both compliance
    /// surfaces share one palette.
    nonisolated static func statusColor(for glyph: MedicationDetailStore.VerlaufGlyph) -> Color {
        switch glyph {
        case .onTime: HLColor.statusOK
        case .late: HLColor.statusWarn
        case .missed: HLColor.statusBad
        case .noSchedule: HLText.tertiary.opacity(0.4)
        }
    }
}

/// Per-day circle in the Verlauf track.
///
/// **v0.8.5 WFIX-COMPLIANCE fix 2 — status-colour recolor.** The operator's
/// on-device read: "die Kreise sind immer noch monochrom, dachte du hättest
/// das schon implementiert." The dots previously encoded on-time / late /
/// missed purely through SF Symbol *style* (filled / dashed / outlined) on a
/// monochrome `HLText` ramp — that drift left them looking grey next to the
/// W-B recoloured heatmap squares. They now fill with the app's status
/// tokens (green = on-time, yellow = late, red = missed), matching
/// `ComplianceStatusPalette` on `ComplianceHeatmapSection` so every
/// compliance surface tells the same green/yellow/red story. The glyph
/// *shape* stays differentiated too (filled vs. dashed vs. hollow) so the
/// read survives colour-blindness + the legend.
private struct GlyphDot: View {
    let glyph: MedicationDetailStore.VerlaufGlyph

    var body: some View {
        Image(systemName: symbolName)
            .font(.hlIcon(HLIconSize.sm, weight: .regular))
            .foregroundStyle(tint)
            .frame(height: 18)
    }

    private var symbolName: String {
        switch glyph {
        case .onTime: "circle.fill"
        case .late: "circle.dashed"
        // #188 (8): the same sign as the dashboard sheet's missed row.
        case .missed: "xmark.circle.fill"
        case .noSchedule: "minus"
        }
    }

    /// Status-semantic fill (green / yellow / red). No-schedule days stay a
    /// muted neutral so an off-day reads as inert "nothing due," not as a
    /// false-green "all good". Delegates to the test-reachable seam on
    /// `VerlaufGlyphTrack` so the mapping has a single source of truth.
    private var tint: Color {
        VerlaufGlyphTrack.statusColor(for: glyph)
    }
}

private struct LegendEntry: View {
    let systemName: String
    let color: Color
    let label: String

    var body: some View {
        HStack(spacing: HLSpace.xs) {
            Image(systemName: systemName)
                .font(.hlIcon(HLIconSize.xs, weight: .regular))
                .foregroundStyle(color)
            Text(label)
                .hlText(.footnote)
        }
    }
}
