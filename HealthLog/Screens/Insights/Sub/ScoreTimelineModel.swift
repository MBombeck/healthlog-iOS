import Foundation

/// **What the score page "Verlauf" shows** (concept C, feature
/// `insights.score-detail-v2`, contract #203 of 29 Nov 2026: one page for
/// readiness, the sleep score, the health score, stress and strain).
///
/// From the top: the day picker, one card with the small ring of the picked
/// day, its coverage and the month's mean, the 7 or 30 day bars with the
/// picked day in full ink; then "Was hier zählt" with the parts of that day
/// (the reading against the usual, the part's 0 to 100); then "Alle Werte"
/// and "Berechnung". No prose and no "Was ist" card: the method stands in
/// ``Method``, the sheet behind "Berechnung", built from the served `method`.
///
/// Pure: built from the server's `detail` (``ScoreDetail``), testable off the
/// main actor. The app formats and works nothing out: no usual, no mean, no
/// band of its own.
struct ScoreTimelineModel: Equatable {
    /// The bars shown: the last week or the whole month.
    enum Window: Int, HLRangeOption {
        case week = 7
        case month = 30

        var id: Int {
            rawValue
        }

        /// The same period of every other chart page ("W", "M").
        private var period: HLTimeRange {
            self == .week ? .week : .month
        }

        var label: String {
            period.label
        }

        var rangeAccessibilityLabel: String {
            period.rangeAccessibilityLabel
        }
    }

    /// One stored day of the course.
    struct Bar: Equatable, Identifiable {
        let day: String
        let date: Date
        let value: Double
        var id: String {
            day
        }

        /// The middle of the day, where the bar stands on the time axis.
        var midday: Date {
            date.addingTimeInterval(12 * 3600)
        }
    }

    /// One part of the picked day's score.
    struct Factor: Equatable, Identifiable {
        let id: String
        let label: String
        /// "54 bpm, üblich 58"; `nil` where the day keeps no reading.
        var meta: String?
        /// The part's 0 to 100 ("96"); `nil` where it has none.
        var valueText: String?
        /// The row's symbol (``ScoreFactorSymbol``); `nil` draws none.
        var symbol: String?
        var target: ScoreDetailModel.Target?
        /// The served band of the part's 0 to 100: a health score pillar's
        /// own band, else the band of the score's criteria that holds it.
        /// The number takes its colour; `nil` keeps the ink.
        var band: HLScoreBand?

        /// Name, number, the band's word where the number is coloured, then
        /// the reading.
        var spokenLabel: String {
            [label, valueText, valueText == nil ? nil : band?.word(), meta].compactMap(\.self).joined(separator: ", ")
        }
    }

    /// One line of the "Berechnung" sheet.
    struct MethodRow: Equatable, Identifiable {
        let id: String
        let title: String
        var detail: String?
        var value: String?
        /// The cited standard's address; the row opens it.
        var link: URL?
    }

    /// The sheet behind "Berechnung": who made the number, what goes in
    /// with which share and over which window, which range means what, the
    /// cited standard. An empty group is left out.
    struct Method: Equatable {
        var origin: [MethodRow] = []
        var inputs: [MethodRow] = []
        var criteria: [MethodRow] = []
        var standard: [MethodRow] = []
    }

    /// The score's id ("READINESS", "SLEEP_SCORE", "HEALTH_SCORE",
    /// "STRESS_SCORE", "STRAIN_SCORE").
    let id: String
    let title: String
    /// The stored days of the window, oldest first.
    var bars: [Bar] = []
    /// The picked day, `YYYY-MM-DD`.
    var selectedDay: String
    /// Today in the account's zone, `YYYY-MM-DD`, as the server sent it.
    var today: String
    /// The picked day's score; `nil` draws the empty ring.
    var score: Double?
    var tone: HLScoreRingTone = .empty
    /// A load (stress, strain) speaks its band the other way round.
    var isLoad = false
    /// "5 von 5 Werten".
    var coverage: String?
    /// "Ø 30 Tage 80", the server's mean.
    var mean: String?
    var factors: [Factor] = []
    /// What stands in the parts' place when a score with parts has none
    /// that day.
    var factorsNote: String?
    /// A health score pillar was held back that day for safety signposting:
    /// the page shows the way to the support.
    var withheld = false
    var method = Method()

    // MARK: - The days

    /// The days the picker steps through: the stored ones, and the picked
    /// one where the course does not reach it.
    var days: [String] {
        let stored = bars.map(\.day)
        return stored.contains(selectedDay) ? stored : (stored + [selectedDay]).sorted()
    }

    private var selectedIndex: Int {
        days.firstIndex(of: selectedDay) ?? 0
    }

    var canGoPrevious: Bool {
        selectedIndex > 0
    }

    var canGoNext: Bool {
        selectedIndex < days.count - 1
    }

    var previousDay: String? {
        canGoPrevious ? days[selectedIndex - 1] : nil
    }

    var nextDay: String? {
        canGoNext ? days[selectedIndex + 1] : nil
    }

    /// Whether `day` lies in the page's window (today and the 29 days
    /// before, as the server reads `day`): a day of "Alle Werte" inside it is
    /// picked on the page.
    func isInWindow(_ day: String, calendar: Calendar = .current) -> Bool {
        guard let end = CalendarDate.localDay(today, calendar: calendar),
              let start = calendar.date(byAdding: .day, value: -(Self.historyDays - 1), to: end) else { return false }
        return day >= CalendarDate.key(forPicked: start, calendar: calendar) && day <= today
    }

    /// The bars of `window`: the last 7 or 30 stored days, or, where the
    /// picked day lies before them, the window that ends on it.
    func visibleBars(_ window: Window) -> [Bar] {
        let size = window.rawValue
        guard bars.count > size else { return bars }
        guard let index = bars.firstIndex(where: { $0.day == selectedDay }), index < bars.count - size else {
            return Array(bars.suffix(size))
        }
        return Array(bars[(index + 1 - min(size, index + 1)) ... index])
    }

    /// "Heute, 29. Nov." on today, "28. Nov." on any other day.
    func dayLabel(now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date = CalendarDate.localDay(selectedDay, calendar: calendar) else { return selectedDay }
        let short = HLDateFormat.dayMonth(date, relativeTo: now, calendar: calendar)
        return selectedDay == today ? String(localized: "insights.scoreDetail.today \(short)") : short
    }

    /// The ring's statement for VoiceOver without the band word
    /// ("Bereitschaft, 28. Nov., 88").
    func ringStatement(now: Date = Date()) -> String {
        [title, dayLabel(now: now), scoreText].compactMap(\.self).joined(separator: ", ")
    }

    var scoreText: String? {
        score.map { "\(Int($0.rounded()))" }
    }

    var fraction: Double {
        score.map { max(0, min(1, $0 / 100)) } ?? 0
    }

    /// The number of stored days of the window beside "Alle Werte".
    var allValuesCount: Int {
        bars.count
    }

    /// The model with another day picked. The day's parts come with the
    /// next build from the server's answer.
    func picking(_ day: String) -> ScoreTimelineModel {
        var model = self
        model.selectedDay = day
        return model
    }
}

// MARK: - The scores the page serves

extension ScoreTimelineModel {
    /// The scores that open this page with the key (`detail` on the single
    /// derived route). Recovery keeps the page it had.
    nonisolated static let scores: Set<String> = ["READINESS", "SLEEP_SCORE", "HEALTH_SCORE", "STRESS_SCORE", "STRAIN_SCORE"]

    /// The scores whose page lists parts; stress and strain have none.
    nonisolated static let scoresWithParts: Set<String> = ["READINESS", "SLEEP_SCORE", "HEALTH_SCORE"]

    /// How many days the page reaches back, today included.
    nonisolated static let historyDays = 30

    /// Whether `metric` opens this page: the key is open and the score has
    /// one. Every other score, and every score without the key, keeps the
    /// page it had (``ScoreDetailPage``).
    nonisolated static func serves(_ metric: String, contract: Bool) -> Bool {
        contract && scores.contains(metric)
    }

    /// The bars of the stored days. A day the app cannot read is left out.
    nonisolated static func bars(_ points: [ScoreDayPoint], calendar: Calendar = .current) -> [Bar] {
        points.sorted { $0.day < $1.day }.compactMap { point in
            CalendarDate.localDay(point.day, calendar: calendar).map { Bar(day: point.day, date: $0, value: point.value) }
        }
    }
}

// MARK: - One page from the server's detail

extension ScoreTimelineModel {
    /// Where the picked day's answer stands.
    enum DayAnswer: Equatable {
        /// Still on its way; the parts' place stays empty.
        case loading
        case loaded(ScoreDetail)
        /// The server sent nothing for the day (a failed read, a `422`).
        case missing
    }

    /// The page of `metric` on `selectedDay`. `answer` is the server's page
    /// for that day, `frame` the newest page read so far: its bars and its
    /// today stand while the picked day loads. `partBands` holds a health
    /// score pillar's own band (the pillar report).
    nonisolated static func page(
        metric: String,
        title: String,
        selectedDay: String,
        answer: DayAnswer,
        frame: ScoreDetail?,
        fallbackToday: String,
        partBands: [String: String] = [:],
        canOpenMood: Bool = true,
        calendar: Calendar = .current
    ) -> ScoreTimelineModel {
        let detail = answer.detail
        let window = detail ?? frame
        var model = ScoreTimelineModel(
            id: metric,
            title: title,
            bars: bars(window?.days ?? [], calendar: calendar),
            selectedDay: selectedDay,
            today: window?.today ?? fallbackToday
        )
        model.isLoad = metric == "STRESS_SCORE" || metric == "STRAIN_SCORE"
        model.method = method(window?.method ?? ScoreMethod(), metric: metric, isLoad: model.isLoad)
        guard let detail else {
            model.score = model.bars.first { $0.day == selectedDay }?.value
            model.tone = model.score == nil ? .empty : .neutral
            if answer == .missing, scoresWithParts.contains(metric) {
                model.factorsNote = String(localized: "insights.scoreDetail.noFactors")
            }
            return model
        }
        model.score = detail.score
        model.tone = .resolve(serverBand: detail.band, hasValue: detail.score != nil)
        // The first line as on the web: how many parts made the score, or,
        // for a score of one source (stress, strain, a device's number),
        // whose number it is. The ring shows the served 0 to 100 with the
        // served band (none for a device), the same number as the day's bar.
        model.coverage = detail.required > 1
            ? String(localized: "insights.scoreDetail.coverage \(detail.present) \(detail.required)")
            : (detail.method.origin == "computed" ? nil : originLabel(detail.method.origin))
        model.mean = detail.mean30.map(meanLine)
        model.factors = detail.components.compactMap { part in
            factor(metric: metric, part: part, criteria: detail.method.criteria, ownBand: partBands[part.key], canOpenMood: canOpenMood)
        }
        if model.factors.isEmpty, scoresWithParts.contains(metric) {
            model.factorsNote = String(localized: "insights.scoreDetail.noFactors")
        }
        model.withheld = !detail.withheld.isEmpty
        return model
    }

    /// "Ø 30 Tage 80".
    nonisolated static func meanLine(_ mean: Double) -> String {
        String(localized: "30-day avg \(HLValueFormat.number(mean, fractionDigits: 0 ... 0))")
    }

    /// One part's row: its name, the reading against the usual, its 0 to
    /// 100 on the right in its served band, the tap to its values. `nil` for
    /// a part without a name.
    nonisolated static func factor(
        metric: String,
        part: ScoreDetail.Component,
        criteria: [ScoreMethod.Criterion],
        ownBand: String? = nil,
        canOpenMood: Bool = true
    ) -> Factor? {
        guard let name = partName(metric: metric, key: part.key, label: part.label) else { return nil }
        let pillar = metric == "HEALTH_SCORE" ? HealthScorePillar(rawValue: part.key) : nil
        let target: ScoreDetailModel.Target? = if let pillar {
            ScoreFactorSymbol.metric(forPillar: pillar).map(ScoreDetailModel.Target.metric)
        } else {
            self.target(key: part.key, route: part.valuesRoute, fallback: contributor(part.key).deepNavKind, canOpenMood: canOpenMood)
        }
        let band = ownBand ?? part.value.flatMap { ScoreMethod.Criterion.band(of: $0, in: criteria) }
        return Factor(
            id: part.key,
            label: name,
            meta: readingLine(metric: metric, key: part.key, observed: part.observed, usual: part.usual),
            valueText: part.value.map { "\(Int($0.rounded()))" },
            symbol: pillar.map(ScoreFactorSymbol.symbol(forPillar:)) ?? ScoreFactorSymbol.symbol(forKey: part.key),
            target: target,
            band: part.value == nil ? nil : HLScoreBand(serverBand: band)
        )
    }

    private nonisolated static func contributor(_ key: String) -> WellnessScorePresentation.Contributor {
        WellnessScorePresentation.Contributor(key: key, value: nil, weight: 0)
    }

    /// The name of a part, or of an input in "Berechnung": a pillar's, a
    /// readiness or sleep part's, the inputs of stress and strain. A key the
    /// app cannot name reads the server's `label`, `nil` without one.
    nonisolated static func partName(metric: String, key: String, label: String?) -> String? {
        if metric == "HEALTH_SCORE" {
            // The activity pillar's two parts in "Berechnung" (server 1.51,
            // #228), named as their measurements are, as on the web.
            if let part = activityPartName(key) { return part }
            let pillar = HealthScorePillar(rawValue: key)
            if case .unknown = pillar, let label = ServerName.shown(own: nil, label: label) { return label }
            return HealthScorePresentation.label(for: pillar)
        }
        switch key {
        case "resting_hr": return WellnessScorePresentation.Contributor.name("rhr", label: label)
        case "workouts": return String(localized: "Workouts")
        default: return WellnessScorePresentation.Contributor.name(key, label: label)
        }
    }

    // MARK: - The reading

    /// "54 bpm, üblich 58", the reading alone without a usual, `nil`
    /// without a reading. The server's label stands as sent.
    nonisolated static func readingLine(
        metric: String,
        key: String,
        observed: ScoreDetail.Observed?,
        usual: Double?
    ) -> String? {
        guard let observed else { return nil }
        let reading: String
        if let label = observed.label, !label.isEmpty {
            reading = label
        } else if let value = observed.value {
            reading = observedText(metric: metric, key: key, value: value, unit: observed.unit ?? "")
        } else {
            return nil
        }
        guard let usual else { return reading }
        let unit = observed.unit ?? ""
        let usualText = switch unit {
        case "breaths/min": HLValueFormat.number(usual, fractionDigits: 1 ... 1)
        case "bpm", "ms": HLValueFormat.number(usual, fractionDigits: 0 ... 1)
        default: value(usual, unit: unit)
        }
        return String(localized: "insights.scoreDetail.reading \(reading) \(usualText)")
    }

    /// The reading, named where a bare number would not say what it is.
    private nonisolated static func observedText(metric: String, key: String, value: Double, unit: String) -> String {
        if metric == "HEALTH_SCORE" {
            switch key {
            // Server 1.51 (#228): decided by the exercise part, the
            // reading is its weekly minutes, never steps.
            case "ACTIVITY" where unit == "min/week":
                return self.value(value, unit: unit)
            case "ACTIVITY":
                return String(localized: "insights.scoreDetail.stepsPerDay \(HLValueFormat.number(value, fractionDigits: 0 ... 0))")
            case "SLEEP":
                return String(localized: "insights.scoreDetail.perNight \(HLTimeFormat.duration(value * 60))")
            case "ADIPOSITY":
                return String(localized: "insights.scoreDetail.waistToHeight \(HLValueFormat.number(value, fractionDigits: 2 ... 2))")
            // One decimal, as on the lab page and on the web: 5.7 and 6.5 are
            // the clinical cut-offs. The whole percent below is for shares.
            case "GLYCAEMIA" where unit == "%":
                return "HbA1c " + HLNumberFormat.percent(value, fractionDigits: 1)
            case "GLYCAEMIA":
                return String(
                    localized: "insights.scoreDetail.fastingGlucose \(HLValueFormat.number(value, fractionDigits: 0 ... 1)) \(unit)"
                )
            default:
                return self.value(value, unit: unit)
            }
        }
        let text = self.value(value, unit: unit)
        if unit == "score", metric == "READINESS" {
            if key == "sleep" { return String(localized: "insights.scoreDetail.sleepScoreValue \(text)") }
            if key == "mood" { return String(localized: "insights.scoreDetail.stabilityValue \(text)") }
        }
        return text
    }

    /// One served value in its unit token, as the reader reads it.
    nonisolated static func value(_ value: Double, unit: String) -> String {
        switch unit {
        case "min":
            return HLTimeFormat.duration(value * 60)
        case "min/week":
            return String(localized: "insights.scoreDetail.perWeek \(HLTimeFormat.duration(value * 60))")
        case "clock":
            let minutes = ((Int(value.rounded()) % 1440) + 1440) % 1440
            return HLTimeFormat.clock(minutesAfterMidnight: minutes)
        case "sd-min":
            return String(localized: "insights.scoreDetail.spreadMinutes \(HLValueFormat.number(value, fractionDigits: 0 ... 0))")
        case "%":
            return HLNumberFormat.percent(Int(value.rounded()))
        case "breaths/min":
            return HLValueFormat.number(value, fractionDigits: 1 ... 1) + "/min"
        case "score":
            return HLValueFormat.number(value, fractionDigits: 0 ... 0)
        case "":
            return HLValueFormat.number(value, fractionDigits: 0 ... 1)
        default:
            return "\(HLValueFormat.number(value, fractionDigits: 0 ... 1)) \(unit)"
        }
    }

    // MARK: - Where a row leads

    /// Where a part's row leads: the mood page for mood, else the metric the
    /// server's `valuesRoute` names (its last segment is the web's Insights
    /// slug), else the app's own mapping of the key.
    nonisolated static func target(
        key: String,
        route: String?,
        fallback: MetricKind?,
        canOpenMood: Bool
    ) -> ScoreDetailModel.Target? {
        if key == "mood" { return canOpenMood ? .mood : nil }
        if let last = route?.split(separator: "/").last.map(String.init),
           let kind = InsightsLayoutTileId.kind(forSlug: last) ?? MetricTypeKindResolver.kind(forMetricType: last)
        {
            return .metric(kind)
        }
        return fallback.map(ScoreDetailModel.Target.metric)
    }

    // MARK: - "Berechnung"

    /// Parts that only take points off: they carry no share by design.
    private nonisolated static let partsWithoutShare: Set<String> = ["temperature", "spo2"]

    /// The "Berechnung" of a score, from the served `method` alone.
    nonisolated static func method(_ method: ScoreMethod, metric: String, isLoad: Bool) -> Method {
        var result = Method()
        let origin = originLabel(method.origin) ?? String(localized: "insights.scoreDetail.method.computed")
        result.origin = [MethodRow(id: "origin", title: origin)]
        let named = method.inputs.compactMap { input in
            partName(metric: metric, key: input.key, label: input.label).map { (input, $0) }
        }
        result.inputs = named.map { input, name in
            MethodRow(id: input.key, title: name, detail: input.window.map(windowText), value: input.weight.map(shareText))
        }
        // The shares are the true ones: what a row is missing for stands in
        // one last row, so the list adds up. A listed part whose share the
        // server does not say may be that rest, so then nothing is claimed.
        let hasUnknownShare = named.contains { $0.0.weight == nil && !partsWithoutShare.contains($0.0.key) }
        if !hasUnknownShare, let rest = WellnessScorePresentation.unnamedShare(named.compactMap(\.0.weight)) {
            result.inputs.append(MethodRow(
                id: "rest",
                title: String(localized: "insights.score.rest"),
                value: shareText(rest)
            ))
        }
        result.criteria = method.criteria.enumerated().map { index, criterion in
            MethodRow(
                id: "criterion.\(index)",
                title: String(localized: "insights.scoreDetail.method.range \(number(criterion.min)) \(number(criterion.max))"),
                value: HLScoreBand.legendWord(serverBand: criterion.band, isLoad: isLoad)
            )
        }
        if let minimum = method.minimum, !method.criteria.isEmpty {
            result.criteria.append(MethodRow(
                id: "minimum",
                title: String(localized: "insights.scoreDetail.method.minimum"),
                value: String(localized: "insights.scoreDetail.coverage \(minimum.count) \(minimum.of)")
            ))
        }
        if let standard = method.standard {
            result.standard = [MethodRow(id: "standard", title: standard.name, link: URL(string: standard.url))]
        }
        return result
    }

    /// "Letzte Nacht gegen 30 Nächte", "14 Nächte", "Letzter Tag".
    nonisolated static func windowText(_ window: ScoreMethod.Window) -> String {
        let night = window.unit == "night"
        guard window.count == 1 else {
            return night
                ? String(localized: "insights.scoreDetail.window.nights \(window.count)")
                : String(localized: "insights.scoreDetail.window.days \(window.count)")
        }
        guard let against = window.against else {
            return night
                ? String(localized: "insights.scoreDetail.window.lastNight")
                : String(localized: "insights.scoreDetail.window.lastDay")
        }
        return night
            ? String(localized: "insights.scoreDetail.window.lastNightAgainst \(against)")
            : String(localized: "insights.scoreDetail.window.lastDayAgainst \(against)")
    }

    /// "25 %".
    nonisolated static func shareText(_ weight: Double) -> String {
        HLNumberFormat.percent(Int((weight * 100).rounded()))
    }

    /// Whose number it is, from the method's `origin`; `nil` for a word this
    /// build does not know.
    nonisolated static func originLabel(_ origin: String?) -> String? {
        switch origin {
        case "computed": String(localized: "insights.scoreDetail.method.computed")
        case "estimate": String(localized: "insights.scores.origin.estimate")
        case "device": String(localized: "insights.scores.origin.device")
        default: nil
        }
    }

    private nonisolated static func number(_ value: Double) -> String {
        HLValueFormat.number(value, fractionDigits: 0 ... 0)
    }
}

extension ScoreTimelineModel.DayAnswer {
    var detail: ScoreDetail? {
        if case let .loaded(detail) = self { detail } else { nil }
    }
}

// MARK: - The rows' symbols, in one place

/// **The symbols of the page's rows, in one place.**
///
/// Mockup C, which the maintainer chose for this page, gives every part and
/// both closing rows a symbol on a tile (secondary ink, the tile the app's
/// rows use). On the start page he decided on 28 Nov 2026 that cards and rows
/// carry none. Should this page follow, ``isShown`` set to `false` takes
/// every symbol off the page: the rows then start at their text.
enum ScoreFactorSymbol {
    /// The one switch for every symbol of the score page "Verlauf".
    nonisolated static let isShown = true

    /// "Alle Werte".
    nonisolated static var allValues: String? {
        isShown ? "list.bullet" : nil
    }

    /// "Berechnung".
    nonisolated static var method: String? {
        isShown ? "sum" : nil
    }

    /// The symbol of a readiness or sleep score part.
    nonisolated static func symbol(forKey key: String) -> String? {
        guard isShown else { return nil }
        if let kind = WellnessScorePresentation.Contributor(key: key, value: nil, weight: 0).deepNavKind {
            return kind.descriptor.sfSymbol
        }
        return switch key {
        case "mood": "face.smiling"
        case "sufficiency": "clock"
        case "efficiency": "bed.double"
        case "consistency": "repeat"
        case "timing": "alarm"
        case "composition": "square.stack.3d.up"
        default: "circle.dashed"
        }
    }

    /// The symbol of a health score pillar.
    nonisolated static func symbol(forPillar pillar: HealthScorePillar) -> String? {
        guard isShown else { return nil }
        if let kind = metric(forPillar: pillar) { return kind.descriptor.sfSymbol }
        return switch pillar {
        case .wellbeing: "face.smiling"
        case .lipids: "drop"
        default: "circle.dashed"
        }
    }

    /// The metric page a pillar's row opens; `nil` for a pillar without one.
    nonisolated static func metric(forPillar pillar: HealthScorePillar) -> MetricKind? {
        switch pillar {
        case .bloodPressure: .bloodPressure
        case .glycaemia: .glucose
        case .sleep: .sleep
        case .adiposity: .weight
        case .activity: .steps
        default: nil
        }
    }
}
