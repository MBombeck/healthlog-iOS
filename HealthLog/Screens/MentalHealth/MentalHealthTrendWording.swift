import Foundation

/// The change line of a result, worded as the web words it
/// (`assessment-trend-note.tsx`): since the previous check-in, and from the
/// third check-in on also since the first, each with the server's verdict
/// against the meaningful-change threshold. Neutral by design: a change, its
/// size and whether it reaches the threshold; no band words, no advice. The
/// sentences are the web catalogue's `mentalHealth.trend.*`, word for word.
enum MentalHealthTrendWording {
    enum Since: Equatable {
        case previous
        case first
    }

    struct Line: Equatable {
        let since: Since
        let date: Date
        let change: Int
        let verdict: MentalHealthTrendDTO.Verdict
        let threshold: Int
    }

    /// The lines a trend gives, in reading order. None for a first check-in.
    static func lines(for trend: MentalHealthTrendDTO) -> [Line] {
        guard let previous = trend.previous,
              let changeFromPrevious = trend.changeFromPrevious,
              let previousDate = MentalHealthDateFormat.date(previous.takenAt) else { return [] }
        var lines: [Line] = []
        if let verdict = trend.sincePrevious {
            lines.append(Line(
                since: .previous,
                date: previousDate,
                change: changeFromPrevious,
                verdict: verdict,
                threshold: trend.threshold
            ))
        }
        if trend.n >= 3, let verdict = trend.sinceFirst, let change = trend.changeFromFirst,
           let firstDate = MentalHealthDateFormat.date(trend.first.takenAt)
        {
            lines.append(Line(since: .first, date: firstDate, change: change, verdict: verdict, threshold: trend.threshold))
        }
        return lines
    }

    /// "+3" or "−4" carries its sign in front of the counted points, so
    /// the plural follows the size of the change.
    static func sign(_ change: Int) -> String {
        if change > 0 { return "+" }
        if change < 0 { return "\u{2212}" }
        return ""
    }

    /// One line as a sentence: the change since the date, then the verdict.
    static func text(_ line: Line) -> String {
        let date = HLDateFormat.date(line.date, style: .numeric)
        let sign = sign(line.change)
        let points = abs(line.change)
        let change = switch line.since {
        case .previous: String(localized: "mentalHealth.trend.sincePrevious \(date) \(sign) \(points)")
        case .first: String(localized: "mentalHealth.trend.sinceFirst \(date) \(sign) \(points)")
        }
        let threshold = line.threshold
        let verdict = switch line.verdict {
        case .improved: String(localized: "mentalHealth.trend.verdict.improved \(threshold)")
        case .worsened: String(localized: "mentalHealth.trend.verdict.worsened \(threshold)")
        case .withinThreshold: String(localized: "mentalHealth.trend.verdict.withinThreshold \(threshold)")
        }
        return "\(change) \(verdict)"
    }
}
