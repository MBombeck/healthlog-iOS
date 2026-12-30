import SwiftUI

/// The result phase, top to bottom:
/// 1. iff the item-9 flag is set, the ``MentalHealthCrisisCard``, above the
///    numbers as on the web ("support before numbers"; Alex, 13 Dec 2026).
///    Its wording, trigger and actions are unchanged; only the place moved.
/// 2. The result card: the total "von 27" with its band (a descriptive
///    screen label, never a diagnosis), the change since the previous
///    check-in from the server's trend, the gentle "consider a professional"
///    note when the threshold is crossed, and the screening disclaimer.
/// 3. The score trend with the new point last, larger and labelled.
/// 4. "Verlauf" for every past check-in, then the licence line and sources.
/// "Fertig" in the bar leads back to the overview.
///
/// SAFETY: the crisis card here renders strictly from ``MentalHealthStore/Result``
/// (server-driven when online, bundled fallback when the upload failed / the
/// server omitted the set) — it appears even on an offline submit.
struct MentalWellbeingResult: View {
    @Bindable var store: MentalHealthStore
    let onOpenHistory: (MentalHealthInstrument) -> Void

    /// What the page stacks, in order; the crisis card leads when it shows.
    enum Block: Equatable {
        case crisis
        case result
        case chart
        case history
        case attribution
    }

    nonisolated static func blocks(for result: MentalHealthStore.Result, chartPoints: Int, hasHistory: Bool) -> [Block] {
        var blocks: [Block] = []
        if result.crisis != nil { blocks.append(.crisis) }
        blocks.append(.result)
        // One dot is no trend; the first check-in shows its number alone.
        if chartPoints >= 2 { blocks.append(.chart) }
        if hasHistory { blocks.append(.history) }
        blocks.append(.attribution)
        return blocks
    }

    var body: some View {
        if let result = store.result {
            let points = MentalHealthStore.resultPoints(for: result, history: store.history)
            let hasHistory = store.history.contains { $0.instrument == result.instrument }
            VStack(alignment: .leading, spacing: HLSpace.md) {
                ForEach(Self.blocks(for: result, chartPoints: points.count, hasHistory: hasHistory), id: \.self) { block in
                    switch block {
                    case .crisis:
                        if let crisis = result.crisis {
                            // SAFETY — item-9 crisis card, gated strictly on the flag.
                            MentalHealthCrisisCard(crisis: crisis)
                                .accessibilityIdentifier("mentalHealth.crisisCard")
                        }
                    case .result:
                        resultCard(result)
                    case .chart:
                        MentalHealthHistoryChart(instrument: result.instrument, points: points)
                            .accessibilityIdentifier("mentalHealth.result.chart")
                    case .history:
                        HLButton("mentalHealth.card.history", variant: .secondary) {
                            onOpenHistory(result.instrument)
                        }
                        .accessibilityIdentifier("mentalHealth.result.history")
                    case .attribution:
                        MentalWellbeingAttribution(instrument: result.instrument)
                    }
                }
                // Never beside the crisis card: support is not mixed with a
                // question about storage.
                if result.crisis == nil, let export = store.appleHealth, export.offersCard {
                    AssessmentHealthOfferCard(export: export)
                }
            }
        }
    }

    /// Everything that belongs to the result stands in its card: the
    /// offline note under the title (only when the result is not the server's
    /// yet), the score and band, the change line, the screening disclaimer
    /// where the score is read (1.0.3, App Review 1.4.1).
    private func resultCard(_ result: MentalHealthStore.Result) -> some View {
        HLCard("mentalHealth.result.title") {
            VStack(alignment: .leading, spacing: HLSpace.md) {
                if !result.serverDerived {
                    Text("mentalHealth.result.provisionalNote")
                        .hlText(.note)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("mentalHealth.result.status")
                }
                scoreBlock(result)
                if let trend = store.resultTrend {
                    let lines = MentalHealthTrendWording.lines(for: trend)
                    if !lines.isEmpty {
                        VStack(alignment: .leading, spacing: HLSpace.xs) {
                            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                                Text(verbatim: MentalHealthTrendWording.text(line))
                                    .hlText(.prose)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("mentalHealth.result.trend")
                    }
                }
                if result.showConsiderProfessional {
                    // A line of the card in body ink instead of a
                    // grey box inside it; the stronger ink keeps it noticed.
                    Text(considerKey(result))
                        .hlText(.prose)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if result.wording == .unvalidatedTranslation {
                    // Answered in HealthLog's own translation: said
                    // once, where the score is read.
                    Text("mentalHealth.wording.resultUnvalidated")
                        .hlText(.note)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("mentalHealth.result.wordingNote")
                }
                Text("mentalHealth.disclaimer")
                    .hlText(.note)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("mentalHealth.result.disclaimer")
            }
        }
    }

    /// The score is the page's one key figure, read against the scale's end
    /// ("7 von 27"); the band is its status, as a capsule at the trailing
    /// edge like on every detail head. At the accessibility sizes the band
    /// moves under the score.
    private func scoreBlock(_ result: MentalHealthStore.Result) -> some View {
        HLAdaptiveStack(alignment: .top) { stacked in
            VStack(alignment: .leading, spacing: HLSpace.xxs) {
                HLCardLabel("mentalHealth.result.totalLabel")
                HStack(alignment: .firstTextBaseline, spacing: HLSpace.xs) {
                    HLValueText(Double(result.totalScore), unit: .plain, size: .hero)
                        .accessibilityIdentifier("mentalHealth.result.totalScore")
                    Text("mentalHealth.result.scoreOf \(result.instrument.maxScore)")
                        .hlText(.valueUnit)
                        .accessibilityIdentifier("mentalHealth.result.scoreOf")
                }
                .accessibilityElement(children: .combine)
            }
            if !stacked { Spacer(minLength: HLSpace.sm) }
            HLBadge(Self.bandLabel(instrument: result.instrument, band: result.severityBand))
        }
    }

    /// The localized band name ("Mild"), looked up as a whole key.
    nonisolated static func bandLabel(instrument: MentalHealthInstrument, band: String) -> String {
        // A plain String first: an interpolated LocalizationValue would turn
        // the parts into format arguments and miss the catalogue.
        let key = "mentalHealth.band.\(instrument.rawValue).\(band)"
        return String(localized: String.LocalizationValue(key))
    }

    /// Instrument-specific, direction-aware follow-up wording from the current
    /// web contract. Every message remains a suggestion, never a diagnosis.
    private func considerKey(_ result: MentalHealthStore.Result) -> LocalizedStringKey {
        LocalizedStringKey(Self.followUpHintKey(result.instrument))
    }

    /// The catalog key of the follow-up hint, built as a plain String first:
    /// an interpolated literal would be looked up as the format
    /// `mentalHealth.followUpHint.%@`, which the catalog does not have.
    nonisolated static func followUpHintKey(_ instrument: MentalHealthInstrument) -> String {
        "mentalHealth.followUpHint.\(instrument.keySegment)"
    }
}
