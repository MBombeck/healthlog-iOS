import SwiftUI

/// All-time milestones strip.
///
/// Small Apple-Award-sticker row that surfaces broad, all-time-cumulative
/// achievements that don't belong in the metric-by-metric record grid:
/// "100 Tage geloggt", "100k Schritte gesamt", "Erste Monat-Streak".
///
/// **Why we synthesise these locally:** the server doesn't ship a
/// dedicated milestones surface and the operator's mental model is
/// "Achievements = collection-game shelf, Milestones = single-line
/// proof that I've been here a while". Computing them from
/// `enrichedRecords` keeps the strip rendering even when the back-end
/// has no records of its own to surface.
///
/// **Anatomy** (horizontal scroll):
/// - 36pt SF Symbol in a tinted circle (mono Theme-2.0 surface, not the
///   record's kind tint — milestones are app-anchor, not metric-anchor).
/// - 13pt-semibold label.
///
/// **Empty state**: when no milestone qualifies, the strip omits itself
/// via the parent's `if !milestones.isEmpty` guard.
struct MilestoneStrip: View {
    let milestones: [Milestone]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: HLSpace.md) {
                ForEach(milestones) { milestone in
                    MilestoneSticker(milestone: milestone)
                }
            }
            .padding(.horizontal, HLLayout.pageMargin)
        }
        .scrollClipDisabled()
    }
}

/// One milestone — a small celebratory pill the user has hit.
struct Milestone: Identifiable, Equatable {
    let id: String
    let symbol: String
    /// 1.0.3 / audit row 18 — a String-Catalog KEY, not display copy. These
    /// pills used to carry German literals straight into `Text(String)`, which
    /// does not localize, so the English UI rendered "Erste Bestleistung".
    let titleKey: String

    /// The pill's copy in the current locale. Also the piece the VoiceOver
    /// label interpolates, so both paths resolve through the same catalog entry.
    var localizedTitle: String {
        String(localized: String.LocalizationValue(titleKey))
    }

    /// Synthesise the canonical milestones from the user's enriched
    /// records. Returns 0-N pills depending on which thresholds the
    /// user has crossed; the strip never renders empty pills.
    ///
    /// **Rules** (operator-validated):
    /// - `records.milestone.first` — at least one record exists.
    /// - `records.milestone.hundredDays` — a record whose
    ///   `sparklineValues.count >= 100`.
    /// - `records.milestone.weekStreak` — at least one streak record with
    ///   `value >= 7`.
    /// - `records.milestone.monthStreak` — at least one streak record with
    ///   `value >= 30`.
    static func synthesise(from records: [PersonalRecord]) -> [Milestone] {
        guard !records.isEmpty else { return [] }
        var out: [Milestone] = [
            .init(id: "first", symbol: "rosette", titleKey: "records.milestone.first")
        ]
        let sparkLong = records.contains { $0.sparklineValues.count >= 100 }
        if sparkLong {
            out.append(.init(id: "100days", symbol: "calendar", titleKey: "records.milestone.hundredDays"))
        }
        let weekStreak = records.contains { isStreak($0) && $0.base.value >= 7 }
        if weekStreak {
            out.append(.init(id: "week-streak", symbol: "flame.fill", titleKey: "records.milestone.weekStreak"))
        }
        let monthStreak = records.contains { isStreak($0) && $0.base.value >= 30 }
        if monthStreak {
            out.append(.init(id: "month-streak", symbol: "flame.circle.fill", titleKey: "records.milestone.monthStreak"))
        }
        return out
    }

    /// A streak row from `StreakComputer`: its slot carries the catalog's
    /// streak word in every language ("Serie", "streak", "reeks", "연속", "racha", "серия", "连续").
    private static func isStreak(_ record: PersonalRecord) -> Bool {
        let slot = (record.base.metricSlot ?? "").lowercased()
        return ["serie", "streak", "reeks", "연속", "racha", "серия", "连续"].contains { slot.contains($0) }
    }
}

private struct MilestoneSticker: View {
    let milestone: Milestone

    var body: some View {
        VStack(spacing: HLSpace.xs) {
            ZStack {
                Circle()
                    .fill(HLSurface.tertiary)
                    .frame(width: 52, height: 52)
                Image(systemName: milestone.symbol)
                    // swiftlint:disable:next dynamic_type_bypass
                    .font(.system(
                        size: 24,
                        weight: .semibold
                    )) // Glyph centred in the fixed 52×52 milestone medallion — sized to the fixed frame, not body text; routing it through
                    // .hero (28pt) would overflow the chip.
                    .foregroundStyle(HLAccent.userBrandTint)
            }
            Text(LocalizedStringKey(milestone.titleKey))
                .font(.hlCaption.weight(.semibold))
                .foregroundStyle(HLText.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                // A fixed column the label wraps in ("Erste" over
                // "Bestleistung"); `maxWidth: 80` in the horizontal scroll
                // cut it to "Erste Bestl…".
                .frame(width: 96)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("records.milestone.a11y \(milestone.localizedTitle)"))
    }
}

#Preview("MilestoneStrip") {
    MilestoneStrip(milestones: [
        Milestone(id: "first", symbol: "rosette", titleKey: "records.milestone.first"),
        Milestone(id: "100days", symbol: "calendar", titleKey: "records.milestone.hundredDays"),
        Milestone(id: "week-streak", symbol: "flame.fill", titleKey: "records.milestone.weekStreak"),
        Milestone(id: "month-streak", symbol: "flame.circle.fill", titleKey: "records.milestone.monthStreak")
    ])
    .padding(.vertical, HLSpace.md)
    .background(HLSurface.primary)
}
