import Foundation

extension ScoreDetailModel {
    /// What the morning read knows about a score beyond its number, for the
    /// score's own page: Home shows the ring and the name only (server 1.50,
    /// #203), so the night in words and a device's own value stand here.
    struct MorningDetails: Equatable {
        /// The server's lines about the night ("6 h 25 min, 35 min less than
        /// usual"), shown before the assessment.
        var lines: [String] = []
        /// Each device score under the vendor's name and on the vendor's
        /// scale ("WHOOP Sleep Performance 85 of 100"), shown under the rows.
        var deviceValues: [String] = []
    }

    /// The morning card that carries a score: the night's for the sleep
    /// score, today's for readiness. Its lines are the night in words; the
    /// lines of today's card name readiness' parts, which the rows of the
    /// page already are, so only its device values are taken. Every other
    /// score, and a morning that was not read, has none.
    @MainActor
    static func morningDetails(metric: String, morning: DailyMorning?) -> MorningDetails {
        let kind: DailyMorning.Card.Kind? = switch metric {
        case "SLEEP_SCORE": .night
        case "READINESS": .todayDifferent
        default: nil
        }
        guard let kind, let card = morning?.cards.first(where: { $0.kindToken == kind }) else { return MorningDetails() }
        return MorningDetails(
            lines: kind == .night ? card.lines.map(\.text).filter { !$0.isEmpty } : [],
            deviceValues: card.sourceValues.map { "\($0.label) \(TodayMorningPresentation.sourceValueText($0))" }
        )
    }

    /// This model with the morning's details: the lines before the
    /// explanation, the device values after the footnotes.
    func adding(_ details: MorningDetails) -> ScoreDetailModel {
        var model = self
        model.explanation = details.lines.filter { !explanation.contains($0) } + explanation
        model.footnotes += details.deviceValues.filter { !footnotes.contains($0) }
        return model
    }
}
