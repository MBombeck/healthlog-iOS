import Foundation

/// What the result page shows beside the score: the change line from the
/// server's trend and the points of the score trend with the new one last.
/// Both read only what the history load after a submit brings in; nothing
/// here asks the server for more.
extension MentalHealthStore {
    /// The trend of the shown result's instrument, but only once it ends on
    /// this very result (as the web counts it): a trend from before the
    /// submit, or the provisional offline result, shows no change line.
    var resultTrend: MentalHealthTrendDTO? {
        guard let result else { return nil }
        return Self.trend(for: result, in: trends)
    }

    nonisolated static func trend(
        for result: Result,
        in trends: [MentalHealthTrendDTO]
    ) -> MentalHealthTrendDTO? {
        guard result.serverDerived, let takenAt = result.takenAt.flatMap(MentalHealthDateFormat.date) else { return nil }
        return trends.first { trend in
            trend.instrument == result.instrument
                && MentalHealthDateFormat.date(trend.latest.takenAt) == takenAt
        }
    }

    /// One dated score of the result's chart.
    struct ScorePoint: Equatable {
        let id: String
        let date: Date
        let score: Int
        let band: String
    }

    /// Oldest first, the new result last. The history after a submit holds
    /// the new row already; when it does not (offline, provisional, or the
    /// reload failed) the result itself is added at its own moment, so the
    /// new point is always the last and largest one.
    nonisolated static func resultPoints(
        for result: Result,
        history: [MentalHealthAssessmentDTO],
        now: Date = .now
    ) -> [ScorePoint] {
        var points = history
            .filter { $0.instrument == result.instrument }
            .compactMap { row -> ScorePoint? in
                guard let date = MentalHealthDateFormat.date(row.takenAt) else { return nil }
                return ScorePoint(id: row.id, date: date, score: row.totalScore, band: row.severityBand)
            }
        let newID = result.assessmentID ?? "result"
        let own = points.first { $0.id == newID }
        points.removeAll { $0.id == newID }
        let date = own?.date ?? result.takenAt.flatMap(MentalHealthDateFormat.date) ?? now
        // `takenAt` is day-resolution, so a second check-in of the same day
        // ties the first; the new point still has to be the last one.
        let after = points.map(\.date).max().map { $0.addingTimeInterval(1) }
        points.append(ScorePoint(
            id: newID,
            date: after.map { max(date, $0) } ?? date,
            score: own?.score ?? result.totalScore,
            band: own?.band ?? result.severityBand
        ))
        return points.sorted { $0.date < $1.date }
    }
}
