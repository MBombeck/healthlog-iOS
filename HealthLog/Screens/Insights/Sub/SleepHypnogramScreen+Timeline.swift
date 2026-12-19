import Foundation

// #209 (server 1.50) — which order the hypnogram card draws.
//
// - `reconstructed == false`: the night's own `segments`, as before.
// - `reconstructed == true` with a `timeline`: the order another writer of the
//   same sleep recorded (usually the asleep and awake times WHOOP writes to
//   Apple Health), over that timeline's span, labelled with its source as on
//   the web. Totals, source and score stay the night's own.
// - `reconstructed == true` without one: the stage totals, as before.
//
// Pure, so the decision is testable without a view host.

extension SleepHypnogramScreen {
    /// The session the lane chart draws, or `nil` when the card shows the
    /// stage totals (or nothing) instead. For a reconstructed night with a
    /// recorded order this is the night with the timeline's span, segments
    /// and awakenings; every other field stays the night's.
    nonisolated static func chartSession(for session: SleepSession) -> SleepSession? {
        guard session.reconstructed else {
            let measured = !session.segments.isEmpty && session.end > session.start
                && !SleepHypnogramLayout.isSummaryShaped(session.segments)
            return measured ? session : nil
        }
        guard let timeline = session.timeline, !timeline.segments.isEmpty,
              timeline.end > timeline.start,
              !SleepHypnogramLayout.isSummaryShaped(timeline.segments) else { return nil }
        return SleepSession(
            night: session.night,
            source: session.source,
            start: timeline.start,
            end: timeline.end,
            asleepMinutes: session.asleepMinutes,
            inBedMinutes: session.inBedMinutes,
            awakeMinutes: session.awakeMinutes,
            awakenings: timeline.awakenings,
            stages: session.stages,
            segments: timeline.segments,
            reconstructed: false,
            sourceDiscrepancy: session.sourceDiscrepancy,
            timeZone: session.timeZone
        )
    }

    /// "Verlauf von Apple Health" under a chart drawn from another writer's
    /// order (web `insights.sleep.hypnogram.timelineSource`); `nil` for a
    /// measured night, which draws its own segments.
    nonisolated static func timelineSourceCaption(for session: SleepSession) -> String? {
        guard session.reconstructed, chartSession(for: session) != nil,
              let source = session.timeline?.source, !source.isEmpty else { return nil }
        let name = SourcePriorityRow.localizedLabel(forSource: source)
        return String(localized: "sleep.hypnogram.timelineSource \(name)")
    }

    /// The chart's VoiceOver label: what it shows, whose order it is when it
    /// is another writer's, and how often the sleeper woke in it.
    nonisolated static func chartAccessibilityLabel(for session: SleepSession) -> String {
        var parts = [String(localized: "sleep.hypnogram.a11y")]
        if let caption = timelineSourceCaption(for: session) {
            parts.append(caption)
        }
        if let awakenings = chartSession(for: session)?.awakenings {
            parts.append(String(localized: "sleep.hypnogram.a11y.awakenings \(awakenings)"))
        }
        return parts.joined(separator: ", ")
    }

    /// Stages the legend lists: the night's own and the drawn order's, so a
    /// lane drawn from another writer never goes without its swatch.
    nonisolated static func legendSegments(for session: SleepSession) -> [SleepSegment] {
        guard session.reconstructed, let drawn = chartSession(for: session) else { return session.segments }
        return session.segments + drawn.segments
    }
}
