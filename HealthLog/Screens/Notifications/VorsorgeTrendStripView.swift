import SwiftUI

/// **W-VORSORGE-CARDS (v0.15.1 web-parity) — the discreet 7-day trend strip on
/// a preventive-care card.**
///
/// The iOS mirror of the web `vorsorge-trend-strip.tsx` (v1.18.7): the metric's
/// last seven readings as seven quiet bars (oldest → newest), heights
/// normalised across the window via ``VorsorgeCard/stripHeights(values:)``. The
/// colour is intentionally muted (`HLText.tertiary` at low opacity) so the strip
/// reads as calm context under the metric — never an alarming status signal, in
/// keeping with the no-loud-colour card ethos.
///
/// Pulls the bounded last-7 readings for one metric through the existing
/// `MeasurementsRepository.recent(kind:limit:)` (a single small read per card,
/// SWR-cached by kind) — no new heavy aggregate query. A free-text reminder (no
/// `measurementType`, or a type the capture catalog can't map) renders nothing;
/// a metric with fewer than two readings in the window renders nothing (a single
/// dot is no trend). The fetch is best-effort: any error renders nothing rather
/// than surfacing an alarming failure on a secondary card affordance.
///
/// The view only draws; the read hangs on the card (``VorsorgeTrendStripRead``),
/// because a strip that is still absent starts none.
struct VorsorgeTrendStripView: View {
    let heights: [Double]

    var body: some View {
        HStack(alignment: .bottom, spacing: HLSpace.xxs) {
            ForEach(Array(heights.enumerated()), id: \.offset) { _, h in
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(HLText.tertiary.opacity(0.45))
                    .frame(width: 6, height: CGFloat(h) * 22)
            }
        }
        .frame(height: 22, alignment: .bottom)
        .accessibilityElement()
        .accessibilityLabel(Text("vorsorge.card.trendStrip.label"))
    }
}

/// The strip's bars and the metric they were read for, so a reminder switched
/// to another metric never shows the bars of the old one.
struct VorsorgeTrend: Equatable {
    let measurementType: String
    let heights: [Double]

    /// What the card holds after a read of `type`, and whether it arrived.
    /// Best-effort: a read without an answer keeps the bars of this metric,
    /// so the card does not jump when it comes back on screen. An answer with
    /// fewer than two readings, or a refusal, leaves the strip away.
    ///
    /// `read` gives the readings oldest first.
    @MainActor
    static func read(
        _ type: String,
        holding held: VorsorgeTrend?,
        _ read: () async throws -> [Double]
    ) async -> (trend: VorsorgeTrend?, arrived: Bool) {
        let kept = held?.measurementType == type ? held : nil
        do {
            let values = try await read()
            return (VorsorgeCard.stripHeights(values: values).map { VorsorgeTrend(measurementType: type, heights: $0) }, true)
        } catch {
            let arrived = LoadFreshness.arrived(despite: error)
            return (arrived ? nil : kept, arrived)
        }
    }
}

/// Reads the last seven readings of the card's metric into `trend`; `nil`
/// while there is no trend to draw. A card that comes back soon after does
/// not ask again (``LoadFreshness``).
struct VorsorgeTrendStripRead: ViewModifier {
    let measurementType: String?
    @Binding var trend: VorsorgeTrend?

    @Environment(\.appContainer) private var container

    func body(content: Content) -> some View {
        content.hlFreshTask(id: measurementType) { await load() }
    }

    private func load() async -> Bool {
        guard
            let measurementType,
            let kind = VorsorgeNextDue.prefillKind(forServerType: measurementType),
            let container else
        {
            trend = nil
            return true
        }
        let repo = container.measurementsRepo
        let result = await VorsorgeTrend.read(measurementType, holding: trend) {
            // Newest first from the server, the bars read left (older) to
            // right (newest).
            try await repo.recent(kind: kind, limit: 7).map(\.primaryValue).reversed()
        }
        trend = result.trend
        return result.arrived
    }
}
