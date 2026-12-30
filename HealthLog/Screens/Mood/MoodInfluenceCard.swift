import SwiftUI

/// The **"Influence on mood"** card (the Daylio payoff) on the
/// Insights → Mood page. Renders the server's `tagInfluence` rows
/// (`GET /api/mood/insights`, server v1.11.5): per tag, the average daily mood
/// on days the tag is PRESENT vs ABSENT, the `delta`, and a `confidence` band.
///
/// **ASSOCIATION, NEVER CAUSE.** Each row is a statistical association over a
/// short window. The card carries a standing "association, not cause" caption
/// and adds no causal/clinical language (MDR doctrine). Direction is encoded by
/// **glyph + ink-weight + sign**, NEVER hue — fully monochrome, matching
/// `MoodTagInsightSection`.
///
/// **Honest precision.** The `confidence` band (Low/Med/High) is a restrained
/// micro-pill, never a fake-precise number. The server already enforces a
/// ≥5-day floor per side and a Welch t-test; a row that did not clear the floor
/// simply isn't in the payload, so the card never invents one.
///
/// **Self-suppressing.** Renders nothing when there are no rows — the host keeps
/// the calm empty state for the whole relations region instead.
struct MoodInfluenceCard: View {
    /// Structured taxonomy rows (icon + localized label), strongest swing first.
    let structuredRows: [TagInfluenceRow]
    /// Flat free-text rows (rendered verbatim), strongest swing first.
    let flatRows: [TagInfluenceRow]
    /// Resolves a structured tag's icon/label from the live catalog.
    @Environment(MoodTagCatalogStore.self) private var catalog
    // Gate the expand/collapse spring like the rest of the app.

    @State private var expanded = false

    /// Collapsed cap across BOTH axes — a calm, scannable lead set.
    private static let collapsedCap = 5

    /// Combined, structured-first ordering. We do not interleave by delta: the
    /// curated taxonomy reads first (icon + label), free-text after.
    private var allRows: [TagInfluenceRow] {
        structuredRows + flatRows
    }

    private var visibleRows: [TagInfluenceRow] {
        expanded ? allRows : Array(allRows.prefix(Self.collapsedCap))
    }

    var body: some View {
        if allRows.isEmpty {
            EmptyView()
        } else {
            // The subtitle says what the rows compare. "Associations, not
            // causes" stands once on the page (the correlation panel) and in
            // the method behind the Sources link below; the guide link
            // belongs to the page's (i).
            HLCard("Influence on your mood", subtitle: "mood.influence.caption") {
                VStack(alignment: .leading, spacing: HLSpace.md) {
                    VStack(spacing: HLSpace.sm) {
                        ForEach(visibleRows) { row in
                            MoodInfluenceRowView(
                                row: row,
                                resolvedLabel: label(for: row),
                                resolvedSymbol: symbol(for: row)
                            )
                        }
                    }

                    if allRows.count > Self.collapsedCap {
                        MoodShowMoreLink(isExpanded: $expanded)
                            .accessibilityIdentifier("insights.mood.influence.toggle")
                    }

                    // 1.0.3 (1.4.1) — the method behind the present-vs-absent
                    // comparison; 1.4 B2: at the card's foot.
                    HLSourcesLink(topic: .mood)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("insights.mood.influence")
        }
    }

    /// Localized display label: a structured tag resolves via the catalog
    /// (`labelKey`); a flat tag renders its free-text string verbatim.
    private func label(for row: TagInfluenceRow) -> String {
        // M13: a custom tag's own name comes first.
        if let custom = MoodCustomTagLabel.resolve(row.label) { return custom }
        if let key = row.labelKey {
            return MoodTagCatalogL10n.known(key) ?? catalog.label(forTagKey: row.tag) ?? ServerName.readable(key)
        }
        return catalog.label(forTagKey: row.tag) ?? row.tag
    }

    /// SF Symbol for a structured tag (Lucide-mapped, catalog-aware); a flat
    /// tag with no catalog match falls back to a neutral `tag` glyph.
    private func symbol(for row: TagInfluenceRow) -> String {
        if let symbol = MoodTagSFSymbol.symbol(forLucide: row.icon) {
            return symbol
        }
        return "tag"
    }
}

/// One influence row: tag (icon + label) · a mono delta micro-bar · the signed
/// delta · a restrained confidence pill. Pure presentation — the host resolves
/// the label/symbol so this view stays catalog-agnostic + testable.
struct MoodInfluenceRowView: View {
    let row: TagInfluenceRow
    let resolvedLabel: String
    let resolvedSymbol: String

    var body: some View {
        HStack(spacing: HLSpace.sm) {
            // #270 — the shared glyph column grows with the text size.
            HLRowGlyph(symbol: resolvedSymbol)

            Text(resolvedLabel)
                .hlText(.prose)
                .lineLimit(2)
                .minimumScaleFactor(0.85)

            Spacer(minLength: HLSpace.sm)

            // Direction glyph + signed delta — sign + weight carry valence, no hue.
            HStack(spacing: HLSpace.xs) {
                Image(systemName: row.isPositive ? "arrow.up" : "arrow.down")
                    .font(.hlCaption.weight(row.isPositive ? .semibold : .regular))
                    .foregroundStyle(row.isPositive ? HLText.primary : HLText.secondary)
                Text(Self.deltaString(row.delta))
                    .font(.hlSubhead.weight(.medium))
                    .foregroundStyle(HLText.primary)
                    .monospacedDigit()
            }

            MoodConfidencePill(confidence: row.confidence)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(resolvedLabel))
        .accessibilityValue(Text(Self.accessibilityValue(row, label: resolvedLabel)))
    }

    /// `"+0.7"` / `"−0.4"` (proper minus), locale decimal separator.
    nonisolated static func deltaString(_ delta: Double) -> String {
        let magnitude = HLValueFormat.number(abs(delta), fractionDigits: 1 ... 1)
        return delta >= 0 ? "+\(magnitude)" : "−\(magnitude)"
    }

    /// VoiceOver value: direction + averages + signed delta + sample size +
    /// confidence — the full honest read, in words.
    nonisolated static func accessibilityValue(_ row: TagInfluenceRow, label: String) -> String {
        let withAvg = HLValueFormat.number(row.withAvg, fractionDigits: 1 ... 1)
        let withoutAvg = HLValueFormat.number(row.withoutAvg, fractionDigits: 1 ... 1)
        let signed = deltaString(row.delta)
        let confidence = MoodConfidencePill.label(for: row.confidence)
        return String(
            localized: "Mood \(withAvg) on days with \(label), \(withoutAvg) without. \(signed) difference, based on \(row.minGroupDays) days each side. \(confidence) confidence.",
            comment: "VoiceOver value for one mood tag-influence row"
        )
    }
}

/// The Low/Med/High confidence band beside a row's value. A status in a row
/// is text, never a capsule, so it stays quieter than the delta next to it;
/// monochrome, so it never reads as fake-precise statistical certainty.
struct MoodConfidencePill: View {
    let confidence: MoodConfidence

    var body: some View {
        HLBadge(Self.label(for: confidence), form: .text)
            .accessibilityHidden(true)
    }

    /// Localized band word.
    nonisolated static func label(for confidence: MoodConfidence) -> String {
        switch confidence {
        case .high: String(localized: "High", comment: "Mood relation confidence band: high")
        case .medium: String(localized: "Medium", comment: "Mood relation confidence band: medium")
        case .low: String(localized: "Low", comment: "Mood relation confidence band: low")
        }
    }
}
