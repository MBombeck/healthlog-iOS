import Foundation

// Server 1.50 B (#197): which overlays the hypnogram card shows and
// draws. The overlays belong to the main night's measured timeline; a
// reconstructed night or a summary-shaped one has no timeline, so it gets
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
        !session.segments.isEmpty && !session.reconstructed
            && !SleepHypnogramLayout.isSummaryShaped(session.segments) && session.end > session.start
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

    /// The chosen lines, in slot order, ready for the chart.
    func overlayLines(for session: SleepSession) -> [SleepNightOverlayLine] {
        guard let overlays = drawableOverlays(for: session) else { return [] }
        return shownOverlays.compactMap { kind in
            overlays.lines.first { $0.kind == kind }.flatMap {
                SleepNightOverlayGeometry.line(
                    $0,
                    gridFrom: overlays.from,
                    bucketMinutes: overlays.bucketMinutes,
                    sessionStart: session.start,
                    sessionEnd: session.end
                )
            }
        }
    }
}
