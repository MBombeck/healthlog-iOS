import Foundation

/// **What one tile of the score row shows, the same shape for every score.**
///
/// A ring with its number, the score's name and one line that is always
/// there. The line says one of three things: "nicht von heute" for a score
/// that rests on an earlier day, "Gerätewert" for a device's own number, or
/// the day of the cycle ("Tag 14 von 28"). Otherwise it is empty: colour
/// and number say the band.
///
/// A tile carries no course and no band word. The course stands on the
/// score's page (``ScoreDetailModel/course``), the band's word in the spoken
/// label only.
///
/// Pure: built from what the server sent, testable off the main actor.
struct InsightsScoreTileModel: Equatable, Identifiable {
    /// What stands in the ring's place.
    enum Dial: Equatable {
        /// The score ring: arc, number, tone.
        case score(fraction: Double, value: String?, tone: HLScoreRingTone, isLoad: Bool)
        /// The cycle's own dial with the cycle day in its centre.
        case cycle(HLCycleRing.Model, day: String)
    }

    /// Where a tap leads.
    enum Destination: Equatable {
        /// The score's own page (``ScoreDetailPage``).
        case score(InsightsScoreCardDetail)
        /// The cycle page.
        case cycle
    }

    /// The score's id ("READINESS", "HEALTH_SCORE", "CYCLE").
    let id: String
    /// The name on the tile: the server's `shortLabel` behind
    /// `insights.scores-short-labels`, else the name the app had before
    /// (``name(shortLabel:shortLabels:fallback:)``).
    let name: String
    let dial: Dial
    /// The line under the name; `nil` keeps its room and shows nothing.
    var line: String?
    /// The ring's statement for VoiceOver without the band word ("Bereitschaft
    /// 78 von 100"); ``HLScoreRingLockup`` adds the word.
    let statement: String
    /// What VoiceOver reads after the band word, as a sentence of its own.
    var spokenDetail: String?
    let destination: Destination

    /// The id of the cycle's tile.
    nonisolated static let cycleID = "CYCLE"

    /// The tile's whole spoken label: name, number, then the band or "not
    /// from today" ("Bereitschaft 78 von 100, gut"; "Bereitschaft, nicht von
    /// heute. Zuletzt 81 am 24.11.").
    var spokenLabel: String {
        switch dial {
        case let .score(_, _, tone, isLoad):
            HLScoreRingLockup.spokenLabel(statement, tone: tone, isLoad: isLoad, detail: spokenDetail)
        case .cycle:
            [statement, spokenDetail].compactMap(\.self).joined(separator: ", ")
        }
    }
}

// MARK: - Name and line

extension InsightsScoreTileModel {
    /// The name on the tile. With the server's key the score's `shortLabel`
    /// (the glossary's short form, worded by the server); without the key,
    /// and where the field is missing or empty in spite of it, the name the
    /// app showed before. The app writes no short form of its own.
    nonisolated static func name(shortLabel: String?, shortLabels: Bool, fallback: String) -> String {
        guard shortLabels, let short = shortLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !short.isEmpty else {
            return fallback
        }
        return short
    }

    /// The line under the name of a score, as the web's tile has it (dev
    /// #203, HealthLog#1629): "nicht von heute" for a score that rests on an
    /// earlier day, "Gerätewert" for a device's own number, nothing else.
    /// That a number is an estimate stands on the score's page, and the band
    /// is never worded here.
    nonisolated static func line(tone: HLScoreRingTone, origin: ScoreOrigin) -> String? {
        if tone == .notToday { return String(localized: "insights.derived.scoreRing.notToday") }
        return tone != .empty && origin == .device ? origin.label : nil
    }

    /// "Tag 14 von 28" / "Day 14 of 28".
    nonisolated static func cycleDayLine(day: Int, length: Int) -> String {
        String(localized: "insights.scores.cycleDayOf \(day) \(length)")
    }
}

// MARK: - The tile of a derived score

extension InsightsScoreTileModel {
    /// Readiness, sleep score, recovery, stress or strain.
    ///
    /// A strain that is the device's own (`value.device`) shows the device's
    /// number on the device's scale in a neutral ring, as on the web: the
    /// 0 to 100 bands are HealthLog's and do not apply to it.
    nonisolated static func derived(
        _ dto: DerivedMetricDTO,
        contract: Bool = ServerFeatureKeys.isOpen(.scoreOrigin),
        shortLabels: Bool = ServerFeatureKeys.isOpen(.insightsScoreShortLabels),
        calendar: Calendar = .current,
        language: AppLanguage = .current
    ) -> InsightsScoreTileModel {
        let origin = WellnessScorePresentation.origin(dto, contract: contract)
        let stale = WellnessScorePresentation.isStale(dto)
        let device = stale ? nil : dto.value?.device.flatMap { dto.metric == "STRAIN_SCORE" ? $0 : nil }
        let tone: HLScoreRingTone = device == nil ? WellnessScorePresentation.ringTone(dto) : .neutral
        let title = InsightsDerivedCopy.title(for: dto.metric)
        // VoiceOver hears whose number it is with the full name, as the web
        // names it ("Stress (Schätzwert)").
        let spokenTitle = switch origin {
        case .estimate: WellnessScorePresentation.estimateTitle(dto.metric)
        case .device: [title, origin.label].compactMap(\.self).joined(separator: ", ")
        case .healthLog: title
        }
        let value: String?
        let fraction: Double
        let statement: String
        var detail: String?
        if let device {
            value = HLNumberFormat.decimal(device.value, fractionDigits: 1)
            fraction = device.scaleMax > 0 ? max(0, min(1, device.value / device.scaleMax)) : 0
            statement = spokenTitle
            detail = WellnessScorePresentation.deviceStrainCaption(dto)
        } else if stale {
            // No number of its own: the name, then "not from today" and the
            // line that names the number with its day.
            value = nil
            fraction = 0
            statement = spokenTitle
            detail = WellnessScorePresentation.lastOnText(dto, calendar: calendar, language: language)
        } else {
            value = WellnessScorePresentation.scoreValueText(dto)
            fraction = WellnessScorePresentation.ringFraction(dto) ?? 0
            statement = String(localized: "\(spokenTitle) \(value ?? HLValueFormat.placeholder) of 100")
        }
        return InsightsScoreTileModel(
            id: dto.metric,
            name: name(shortLabel: dto.shortLabel ?? dto.value?.shortLabel?.raw, shortLabels: shortLabels, fallback: title),
            dial: .score(fraction: fraction, value: value, tone: tone, isLoad: WellnessScorePresentation.isLoad(dto)),
            line: line(tone: tone, origin: origin),
            statement: statement,
            spokenDetail: detail,
            destination: .score(.derived(dto))
        )
    }
}

// MARK: - The health score's tile

extension InsightsScoreTileModel {
    /// The health score: the server's composite, the ring in the band of the
    /// number. What set the band and a pillar withheld for safety signposting
    /// stand on the score's page, never on the tile.
    nonisolated static func health(
        _ score: HealthScore,
        shortLabels: Bool = ServerFeatureKeys.isOpen(.insightsScoreShortLabels)
    ) -> InsightsScoreTileModel {
        let title = String(localized: "Health score")
        let tone = HLScoreRingTone.healthScore(score.ringBand)
        return InsightsScoreTileModel(
            id: "HEALTH_SCORE",
            name: name(shortLabel: score.shortLabel, shortLabels: shortLabels, fallback: title),
            dial: .score(
                fraction: max(0, min(1, Double(score.score) / 100)),
                value: String(score.score),
                tone: tone,
                isLoad: false
            ),
            line: line(tone: tone, origin: .healthLog),
            statement: String(localized: "\(title) \(String(score.score)) of 100"),
            destination: .score(.healthScore)
        )
    }
}

// MARK: - The cycle's tile

extension InsightsScoreTileModel {
    /// The cycle as one more tile of the row, for an account that tracks it:
    /// the cycle's dial with the day in its centre and "Tag 14 von 28" as
    /// the line. `nil` without a cycle day, a phase or a cycle length (the
    /// server does not know, and so does the tile).
    nonisolated static func cycle(
        verdict: CycleVerdictDTO,
        prediction: CyclePredictionDTO?,
        stillLearning: Bool
    ) -> InsightsScoreTileModel? {
        guard let day = verdict.dayOfCycle,
              let phase = CycleScreenModel.phase(verdict),
              let ring = CycleScreenModel.ringModel(
                  verdict: verdict,
                  prediction: prediction,
                  centerTitle: "",
                  centerSubtitle: "",
                  suppressFertility: stillLearning
              ) else { return nil }
        let name = String(localized: "cycle.home.title")
        let line = cycleDayLine(day: day, length: ring.cycleLengthDays)
        return InsightsScoreTileModel(
            id: cycleID,
            name: name,
            dial: .cycle(ring, day: String(day)),
            line: line,
            statement: "\(name), \(line)",
            spokenDetail: String(localized: CyclePhaseExplainer.nameKey(for: phase)),
            destination: .cycle
        )
    }
}
