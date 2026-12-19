import Foundation

// Server 1.50 B (#197): which overlays the hypnogram card shows and
// draws. The overlays belong to the timeline the card draws: the main night's
// measured one, or (#209) another writer's recorded order on a
// reconstructed night, whose span they then cover. A reconstructed night
// without such an order or a summary-shaped one has no timeline, so it gets
// neither the switches nor the lines (the server already sends `null` for the
// first).

extension SleepHypnogramScreen {
    /// The night's overlays when the card draws a timeline and there is
    /// something to show; `nil` keeps the card as it was.
    func drawableOverlays(for session: SleepSession) -> SleepNightOverlays? {
        guard let overlays = night?.overlays, Self.drawsTimeline(session),
              !overlays.lines.isEmpty || !overlays.nightValues.isEmpty else { return nil }
        return overlays
    }

    /// The same test `hypnogramBody` makes before it draws the lane chart.
    nonisolated static func drawsTimeline(_ session: SleepSession) -> Bool {
        chartSession(for: session) != nil
    }

    var shownOverlays: [SleepNightOverlayKind] {
        SleepNightOverlaySelection.shown(
            chosen: SleepNightOverlaySelection.decode(overlayChoice),
            overlays: night?.overlays
        )
    }

    func toggleOverlay(_ kind: SleepNightOverlayKind) {
        let next = SleepNightOverlaySelection.toggled(
            kind,
            chosen: SleepNightOverlaySelection.decode(overlayChoice),
            shown: shownOverlays
        )
        overlayChoice = SleepNightOverlaySelection.encode(next)
    }

    /// The chosen lines, in slot order, ready for the chart, laid over the
    /// span of the timeline the chart draws.
    func overlayLines(for session: SleepSession) -> [SleepNightOverlayLine] {
        guard let overlays = drawableOverlays(for: session),
              let chart = Self.chartSession(for: session) else { return [] }
        return Self.overlayLines(overlays, shown: shownOverlays, over: chart)
    }

    /// Pure: each shown line cut to the drawn timeline's span.
    nonisolated static func overlayLines(
        _ overlays: SleepNightOverlays,
        shown: [SleepNightOverlayKind],
        over chart: SleepSession
    ) -> [SleepNightOverlayLine] {
        shown.compactMap { kind in
            overlays.lines.first { $0.kind == kind }.flatMap {
                SleepNightOverlayGeometry.line(
                    $0,
                    gridFrom: overlays.from,
                    bucketMinutes: overlays.bucketMinutes,
                    sessionStart: chart.start,
                    sessionEnd: chart.end
                )
            }
        }
    }
}
