import Foundation

/// **What the detail of a score shows, the same shape for every score.**
///
/// The sleep score's detail is the reference: the explanation first, then
/// "Was zählt hier rein" with one row per value that counts, then the
/// score's course, then what the score is. Readiness, the health score, recovery, strain and stress fill
/// the same shape, so ``ScoreDetailPage`` draws every one of them and no
/// score keeps a layout of its own.
///
/// Where a source has no parts (a device's own number, an estimate from one
/// signal), ``breakdownNote`` says so in a sentence. There is never an empty
/// row and never a made-up part.
///
/// Pure: built from what the server sent, testable off the main actor.
struct ScoreDetailModel: Equatable {
    /// Where a contributor row leads.
    enum Target: Equatable {
        case metric(MetricKind)
        case mood
    }

    /// One value that counts toward the score.
    struct Row: Equatable, Identifiable {
        let id: String
        let label: String
        /// The line under the name: the weight, or why the value is withheld.
        var detail: String?
        /// The value read-out ("82"); `nil` where the server sent none.
        var valueText: String?
        /// The 0…1 fill of the row's ring; `nil` draws the empty ring.
        var fraction: Double?
        /// What the row's ring shows: neutral for a part the server bands
        /// not, the band where it does (a health score pillar, server 1.50).
        var tone: HLScoreRingTone = .neutral
        var target: Target?

        /// The row for VoiceOver: name, value, the band's word where the ring
        /// carries one (painted nowhere), then the line under the name.
        var spokenLabel: String {
            let statement = [label, valueText].compactMap(\.self).joined(separator: ", ")
            guard fraction != nil, tone.band != nil else {
                return [statement, detail].compactMap(\.self).joined(separator: ", ")
            }
            return HLScoreRingLockup.spokenLabel(statement, tone: tone, isLoad: false, detail: detail)
        }
    }

    /// The score's ring at the head of the page: the ring of its tile, by
    /// the same rule (the band, neutral for a device's own value on the
    /// device's scale, the track alone for a value not from today).
    struct Ring: Equatable {
        var fraction: Double
        var value: String?
        var tone: HLScoreRingTone
        var isLoad = false
        /// What VoiceOver reads before the band's word.
        var statement: String
        var spokenDetail: String?

        /// The ring of a tile; `nil` for a tile that shows no score ring.
        init?(_ tile: InsightsScoreTileModel) {
            guard case let .score(fraction, value, tone, isLoad) = tile.dial else { return nil }
            self.fraction = fraction
            self.value = value
            self.tone = tone
            self.isLoad = isLoad
            statement = tile.statement
            spokenDetail = tile.spokenDetail
        }
    }

    /// The score's id ("SLEEP_SCORE", "HEALTH_SCORE").
    let id: String
    let title: String
    /// The ring at the head; `nil` draws none.
    var ring: Ring?
    /// Whose number this is; `nil` for a score HealthLog computes from parts.
    var origin: ScoreOrigin = .healthLog
    /// The explanation, one paragraph per entry, as the server worded it.
    var explanation: [String] = []
    /// The heading over the rows ("Was zählt hier rein", "Werte vom 24.11.").
    var contributorsHeading: String
    var rows: [Row] = []
    /// What stands in the rows' place when the source has none.
    var breakdownNote: [String] = []
    /// The lines under the rows (the window the score rests on, the reason
    /// the server gave).
    var footnotes: [String] = []
    /// The score's course over its window, oldest first. Every score shows
    /// it here, in the same place: the overview's tile carries none. `nil`
    /// below two points and on a server that sends no series.
    var course: ScoreCourse?
    var whatIsTitle: String
    var whatIs: String?
    var caveat: String?

    /// The parts of the page that have something to show, in the page's one
    /// order. The detail building block draws exactly these.
    enum Section: Equatable {
        case explanation
        case contributors
        case breakdownNote
        case course
        case whatIs
    }

    /// "Was hier zählt", the heading over the parts on the score page
    /// "Verlauf", worded as on the web. The older page keeps its own heading.
    nonisolated static var contributorsTitle: String {
        String(localized: "insights.scoreDetail.whatCounts")
    }

    var sections: [Section] {
        var result: [Section] = []
        // Whose number it is stands beside the ring; without a ring, above
        // the explanation.
        if !explanation.isEmpty || (ring == nil && origin.label != nil) { result.append(.explanation) }
        if !rows.isEmpty {
            result.append(.contributors)
        } else if !breakdownNote.isEmpty {
            result.append(.breakdownNote)
        }
        if course != nil { result.append(.course) }
        result.append(.whatIs)
        return result
    }
}

// MARK: - The course of a score

/// The course a score carries, with the window it covers. `nil` below two
/// points, where a line would say nothing.
struct ScoreCourse: Equatable {
    let series: [Double]
    let windowDays: Int

    init?(series: [Double]?, windowDays: Int) {
        guard let series, series.count >= 2 else { return nil }
        self.series = series
        self.windowDays = windowDays
    }

    init?(_ dto: DerivedMetricDTO) {
        self.init(series: dto.value?.series, windowDays: dto.provenance.windowDays)
    }

    /// "Verlauf 30 Tage" / "30-day history".
    var caption: String {
        String(localized: "insights.scores.historyWindow \(windowDays)")
    }
}

// MARK: - Whose number a score is

/// Whose number a score is. It labels the tile and the detail; it never
/// changes their structure.
enum ScoreOrigin: Equatable {
    /// HealthLog's own score from several values (the server's `computed`),
    /// and every score whose origin the server does not state: no label.
    case healthLog
    /// Worked out by HealthLog from heart data, reported by no device.
    case estimate
    /// A device's own number.
    case device

    /// The label on the tile and in the detail ("Schätzwert", "Gerätewert").
    var label: String? {
        switch self {
        case .healthLog: nil
        case .estimate: String(localized: "insights.scores.origin.estimate")
        case .device: String(localized: "insights.scores.origin.device")
        }
    }
}

/// Whose number a score is and, for a device's number, which device's.
struct ScoreSource: Equatable {
    var origin: ScoreOrigin
    /// The source of a device's number; `nil` for every other origin and for
    /// a device the server does not name.
    var device: MeasurementSource?
}

extension WellnessScorePresentation {
    /// The scores that carry `value.origin` (the server's `WellnessScoreValue`).
    nonisolated static let originScores: Set<String> = ["RECOVERY_SCORE", "STRESS_SCORE", "STRAIN_SCORE"]

    /// **Whose number `dto` is** (#203, HealthLog#1603).
    ///
    /// The server resolves it once and sends it as `value.origin` with
    /// `value.deviceSource`; where it does, that is the only thing read. A
    /// server that announces `insights.score-origin` and sends no origin
    /// gets no label, as the contract says.
    ///
    /// A server without the key (1.49 and older) never sends an origin. The
    /// app labelled its stress and strain "Schätzwert" before the field
    /// existed, and they are estimates on that server too, so there the
    /// earlier reading stays (``originBeforeContract(_:)``). Nothing a 1.49
    /// installation shows changes with this build.
    nonisolated static func source(
        _ dto: DerivedMetricDTO,
        contract: Bool = ServerFeatureKeys.isOpen(.scoreOrigin)
    ) -> ScoreSource {
        guard originScores.contains(dto.metric) else { return ScoreSource(origin: .healthLog) }
        if let stated = dto.value?.origin?.raw {
            return switch stated {
            case "estimate": ScoreSource(origin: .estimate)
            case "device": ScoreSource(origin: .device, device: measurementSource(dto.value?.deviceSource?.raw))
            // `computed`, and a word a newer server adds: no label.
            default: ScoreSource(origin: .healthLog)
            }
        }
        return contract ? ScoreSource(origin: .healthLog) : originBeforeContract(dto)
    }

    /// The label's side of ``source(_:contract:)``.
    nonisolated static func origin(
        _ dto: DerivedMetricDTO,
        contract: Bool = ServerFeatureKeys.isOpen(.scoreOrigin)
    ) -> ScoreOrigin {
        source(dto, contract: contract).origin
    }

    /// The reading for a server before `insights.score-origin`, kept as it
    /// was: stress and strain are HealthLog's estimates, a strain with the
    /// device's own day strain and a WHOOP recovery are the device's.
    nonisolated static func originBeforeContract(_ dto: DerivedMetricDTO) -> ScoreSource {
        switch dto.metric {
        case "STRESS_SCORE": ScoreSource(origin: .estimate)
        case "STRAIN_SCORE": ScoreSource(origin: isDeviceStrain(dto) ? .device : .estimate)
        case "RECOVERY_SCORE" where isWhoopNativeRecovery(dto): ScoreSource(origin: .device, device: .whoop)
        default: ScoreSource(origin: .healthLog)
        }
    }

    /// `deviceSource` as the app's source; `nil` for none and for a source
    /// this build does not know.
    nonisolated static func measurementSource(_ wire: String?) -> MeasurementSource? {
        guard let wire, let known = ServerMeasurementSource(rawValue: wire), known != .unknown else { return nil }
        return known.toDomain()
    }

    /// The device recovery's own name for `source` ("WHOOP Recovery", "Oura
    /// Readiness", "Polar Nightly Recharge"), the names the device card
    /// uses; `nil` for a source that writes no recovery of its own.
    nonisolated static func deviceRecoveryName(_ source: ScoreSource) -> String? {
        guard source.origin == .device, let device = source.device else { return nil }
        return DeviceRecoveryPresentation.label(for: device)
    }

    /// "Tagesbelastung deines Geräts: 12,4 von 21" for a strain that is the
    /// device's own (web `STRAIN_SCORE.deviceCaption`); `nil` otherwise.
    nonisolated static func deviceStrainCaption(_ dto: DerivedMetricDTO) -> String? {
        guard dto.metric == "STRAIN_SCORE", let device = dto.value?.device else { return nil }
        let value = HLNumberFormat.decimal(device.value, fractionDigits: 1)
        return String(localized: "insights.strain.deviceCaption \(value) \(Int(device.scaleMax.rounded()))")
    }
}

// MARK: - A derived score's detail

extension ScoreDetailModel {
    /// The detail of a derived score (Readiness, sleep score, recovery,
    /// strain, stress). `assessment` is the single route's text; the batch
    /// carries none.
    nonisolated static func derived(
        _ dto: DerivedMetricDTO,
        assessment: DerivedMetricDTO.Assessment?,
        canOpenMood: Bool = true,
        contract: Bool = ServerFeatureKeys.isOpen(.scoreOrigin)
    ) -> ScoreDetailModel {
        let contributors = WellnessScorePresentation.rankedContributors(dto)
        let source = WellnessScorePresentation.source(dto, contract: contract)
        var model = ScoreDetailModel(
            id: dto.metric,
            title: InsightsDerivedCopy.title(for: dto.metric),
            origin: source.origin,
            contributorsHeading: WellnessScorePresentation.contributorsHeading(dto)
                ?? String(localized: "What counts here"),
            whatIsTitle: InsightsDerivedCopy.whatIsTitle(for: dto.metric),
            whatIs: InsightsDerivedCopy.whatIs(for: dto, source: source),
            caveat: InsightsDerivedCopy.caveat(for: dto, source: source)
        )
        // A score that rests on an earlier day has no assessment.
        if !WellnessScorePresentation.isStale(dto),
           let text = assessment?.text.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
        {
            model.explanation = [text]
        }
        model.ring = Ring(.derived(dto, contract: contract))
        model.course = ScoreCourse(dto)
        model.rows = contributors.map { row(for: $0, canOpenMood: canOpenMood) }
        if !model.rows.isEmpty, let rest = WellnessScorePresentation.unnamedShare(dto) {
            model.rows.append(restRow(share: rest))
        }
        if model.rows.isEmpty {
            model.breakdownNote = breakdownNote(for: dto, source: source)
            model.footnotes = [provenanceLine(for: dto, source: source)]
                + [dto.reason].compactMap(\.self).filter { !$0.isEmpty }
        }
        return model
    }

    nonisolated static func row(
        for contributor: WellnessScorePresentation.Contributor,
        canOpenMood: Bool
    ) -> Row {
        let weight = Int((contributor.weight * 100).rounded())
        // A scored part without a share only takes points off; "0 %" would
        // read as if it did nothing.
        let share = contributor.weight == 0 && contributor.value != nil
            ? String(localized: "insights.score.onlyLowers")
            : String(localized: "Weight · \(HLNumberFormat.percent(weight))")
        let target: Target? = if contributor.key == "mood" {
            canOpenMood ? .mood : nil
        } else {
            contributor.deepNavKind.map(Target.metric)
        }
        return Row(
            id: contributor.key,
            label: contributor.label,
            detail: contributor.gapReason ?? share,
            valueText: contributor.value == nil ? nil : contributor.valueText,
            fraction: contributor.fraction,
            target: target
        )
    }

    /// The share no row above accounts for, so the shares add up.
    nonisolated static func restRow(share: Double) -> Row {
        Row(
            id: "rest",
            label: String(localized: "insights.score.rest"),
            detail: String(localized: "Weight · \(HLNumberFormat.percent(Int((share * 100).rounded())))"),
            valueText: nil,
            fraction: nil,
            target: nil
        )
    }

    /// What stands in the rows' place for a score without parts: the web's
    /// one sentence for an estimate (`insights.scores.estimateNoFactors`) and
    /// for a device's number (`insights.scores.deviceNoFactors`), then how
    /// the number comes about.
    nonisolated static func breakdownNote(for dto: DerivedMetricDTO, source: ScoreSource) -> [String] {
        switch (dto.metric, source.origin) {
        case ("STRAIN_SCORE", .device):
            [
                WellnessScorePresentation.deviceStrainCaption(dto),
                String(localized: "insights.strain.deviceSource")
            ].compactMap(\.self)
        case (_, .device):
            [String(localized: "insights.scores.deviceNoFactors")]
        case let ("STRESS_SCORE", origin):
            estimateNote(origin) + [String(localized: "insights.stress.method")]
        case let ("STRAIN_SCORE", origin):
            estimateNote(origin) + [String(localized: "insights.strain.method")]
        case ("RECOVERY_SCORE", _):
            [String(localized: "insights.recovery.method")]
        default:
            []
        }
    }

    /// The estimate's sentence, only where the number is one.
    private nonisolated static func estimateNote(_ origin: ScoreOrigin) -> [String] {
        origin == .estimate ? [String(localized: "insights.scores.estimateNoFactors")] : []
    }

    /// The window the score rests on, and for recovery which source backs it:
    /// the device by its own name, else the estimate from HRV.
    nonisolated static func provenanceLine(for dto: DerivedMetricDTO, source: ScoreSource) -> String {
        let window = InsightsDerivedCopy.provenanceLine(for: dto.provenance)
        guard dto.metric == "RECOVERY_SCORE" else { return window }
        let backing: String? = switch source.origin {
        case .device where source.device == .whoop: String(localized: "insights.provenance.recovery.whoop")
        case .device:
            WellnessScorePresentation.deviceRecoveryName(source)
                .map { String(localized: "insights.provenance.recovery.device \($0)") }
        default: String(localized: "insights.provenance.recovery.hrv")
        }
        return [window, backing].compactMap(\.self).joined(separator: ", ")
    }
}

// MARK: - The health score's detail

extension ScoreDetailModel {
    /// The detail of the health score: the server's lines about the number as
    /// the explanation, the pillars that carried it as the rows.
    /// `restModeLine` is handed in because its gate reads the modules,
    /// `history` because the course is a read of its own
    /// (`/api/insights/score-history`, oldest first).
    nonisolated static func health(
        _ score: HealthScore,
        report: HealthScorePillarReport?,
        restModeLine: String? = nil,
        history: [Double]? = nil
    ) -> ScoreDetailModel {
        // A pillar withheld for safety signposting is not part of the
        // explanation: its sentence and the way to help stand after the rows
        // (``InsightsHealthScoreExtras``, HealthLog#1606).
        var explanation: [String] = []
        if let setter = score.bandSetterLine { explanation.append(setter) }
        let headline = [
            InsightsHealthScoreContent.comparisonLine(score),
            score.scoreBasis.map(HealthScorePresentation.basisLine)
        ].compactMap(\.self)
        if !headline.isEmpty { explanation.append(headline.joined(separator: "\n")) }
        if let reason = score.deltaReason { explanation.append(HealthScorePresentation.explanation(for: reason)) }
        if let restModeLine { explanation.append(restModeLine) }
        if let tension = InsightsHealthScoreContent.tensionLine(score.tension) { explanation.append(tension) }

        let rows = (score.composition ?? []).map { pillar -> Row in
            let reported = report?.pillars.first { $0.id == pillar }
            let value = reported?.score
            return Row(
                id: pillar.rawValue,
                label: InsightsHealthScoreContent.pillarTitle(pillar, in: report),
                detail: InsightsHealthScoreContent.pillarDetail(pillar, in: score, report: report),
                valueText: InsightsHealthScoreContent.pillarValue(pillar, in: report),
                fraction: value.map { max(0, min(1, $0 / 100)) },
                // The server's band of the pillar, never one from its number.
                tone: .resolve(serverBand: reported?.band, hasValue: value != nil)
            )
        }
        return ScoreDetailModel(
            id: "HEALTH_SCORE",
            title: String(localized: "Health score"),
            ring: Ring(.health(score)),
            explanation: explanation,
            contributorsHeading: String(localized: "What counts here"),
            rows: rows,
            footnotes: InsightsHealthScoreContent.pillarNotes(score) + (report?.reasonLines ?? []),
            course: ScoreCourse(series: history, windowDays: HealthScoreStore.historyDays),
            whatIsTitle: String(localized: "insights.healthScore.whatIs.title"),
            whatIs: String(localized: "insights.healthScore.whatIs.body")
        )
    }
}

// MARK: - Estimates and loads

extension WellnessScorePresentation {
    /// The estimate's full name: "Stress (Schätzwert)" / "Belastung
    /// (Schätzwert)" (web `insights.deviceScores.stress|strain`), the name
    /// VoiceOver reads on the tile. Any other id keeps its metric name.
    nonisolated static func estimateTitle(_ metric: String) -> String {
        switch metric {
        case "STRESS_SCORE": String(localized: "insights.deviceScores.stress")
        case "STRAIN_SCORE": String(localized: "insights.deviceScores.strain")
        default: InsightsDerivedCopy.title(for: metric)
        }
    }

    /// `true` when a STRAIN_SCORE carries the device's own day strain
    /// (`value.device`). It decides the label only on a server before
    /// `insights.score-origin` (``originBeforeContract(_:)``).
    nonisolated static func isDeviceStrain(_ dto: DerivedMetricDTO) -> Bool {
        dto.metric == "STRAIN_SCORE" && dto.value?.device != nil
    }
}
