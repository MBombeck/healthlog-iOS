import Foundation

/// Where the context marks (``ChartContext``) land on a drawn metric chart.
/// Pure: the answer, the chart's date window and the axis zone in,
/// instants and rail positions out.
///
/// Every mark is a calendar day of the record and stands on that day of the
/// chart's axis, which runs in the phone's zone like the day values on it
/// (``MeasurementSeries/onDeviceDays(accountZone:device:)``), from its midnight
/// to the next:
/// a medication change stands in the middle of its day, an illness or a cycle
/// phase covers its days from the first midnight to the one after the last.
/// A mark whose day lies outside the window is left out; a day or a span that
/// reaches past an edge is cut there, so today's change still shows on a
/// window that ends now.
///
/// Mirrors the web's `context-marks.ts`: one dashed line per medication mark,
/// one faint wash per illness, the cycle phases only on a chart of days (a
/// window of at most 90 days, the web's day buckets) and only when switched
/// on. A single day's chart draws hours, where a mark with no time would read
/// as a moment, so it gets none.
public enum ChartContextLayout {
    /// The longest window whose chart still shows days (the web's `day`
    /// bucket, `rangeDays <= 90`); a longer one has no cycle ribbon.
    public static let cycleMaximumDays = 90

    /// The marks of `context` on a chart over `window`, or `nil` when none
    /// falls inside it: a chart with nothing around it draws exactly as
    /// before.
    public static func resolve(
        _ context: ChartContext?,
        window: ClosedRange<Date>,
        rangeDays: Int,
        showCycle: Bool,
        timeZone: TimeZone = .current
    ) -> ChartContextMarks? {
        guard let context, rangeDays > 1, window.lowerBound < window.upperBound else { return nil }
        let days = DayReader(window: window, timeZone: timeZone)

        var lines: [ChartContextMarks.Line] = []
        var anchors: [ChartContextMarks.Anchor] = []
        for mark in foldingStartDoses(context.medications) {
            guard let day = days.span(from: mark.date, through: mark.date) else { continue }
            let at = day.lowerBound.addingTimeInterval(day.upperBound.timeIntervalSince(day.lowerBound) / 2)
            lines.append(.init(id: mark.id, at: at))
            anchors.append(.init(at: at, entry: .medication(mark)))
        }
        var areas: [ChartContextMarks.Span] = []
        for span in context.illnesses {
            guard let range = days.span(from: span.start, through: span.end ?? context.today) else { continue }
            areas.append(.init(id: span.id, range: range))
            anchors.append(.init(at: range.lowerBound, entry: .illness(span)))
        }
        for notice in context.hypertensionNotices {
            guard let day = days.span(from: notice.date, through: notice.date) else { continue }
            let at = day.lowerBound.addingTimeInterval(day.upperBound.timeIntervalSince(day.lowerBound) / 2)
            lines.append(.init(id: notice.id, at: at))
            anchors.append(.init(at: at, entry: .hypertensionNotice(notice)))
        }
        var phases: [ChartContextMarks.PhaseSpan] = []
        var hasCycle = false
        if rangeDays <= cycleMaximumDays {
            for (index, phase) in context.cyclePhases.enumerated() {
                guard let range = days.span(from: phase.start, through: phase.end) else { continue }
                hasCycle = true
                if showCycle { phases.append(.init(id: index, range: range, phase: phase.phase)) }
            }
        }
        guard !anchors.isEmpty || hasCycle else { return nil }
        // Stable: two marks on one day keep the server's order, medication first.
        let ordered = anchors.enumerated()
            .sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }
            .map(\.element)
        return ChartContextMarks(
            window: window,
            lines: lines,
            areas: areas,
            phases: phases,
            anchors: ordered,
            hasCycle: hasCycle
        )
    }

    /// A dose change on its medication's start day folds into the start as
    /// its dose, one mark on that day, as the contract has the server send
    /// it. Kept here too, so an answer that still carries both draws one line.
    public static func foldingStartDoses(_ marks: [ChartContextMedicationMark]) -> [ChartContextMedicationMark] {
        func day(_ mark: ChartContextMedicationMark) -> String {
            "\(mark.medicationId)|\(mark.date)"
        }
        let startDays = Set(marks.filter { $0.kind == .start }.map(day))
        var changeDose: [String: String] = [:]
        for mark in marks where mark.kind == .doseChange && startDays.contains(day(mark)) {
            if let dose = mark.dose, changeDose[day(mark)] == nil { changeDose[day(mark)] = dose }
        }
        return marks.compactMap { mark in
            switch mark.kind {
            case .doseChange where startDays.contains(day(mark)):
                nil
            case .start where mark.dose == nil && changeDose[day(mark)] != nil:
                ChartContextMedicationMark(
                    id: mark.id,
                    medicationId: mark.medicationId,
                    kind: .start,
                    date: mark.date,
                    estimated: mark.estimated,
                    name: mark.name,
                    dose: changeDose[day(mark)],
                    href: mark.href
                )
            default:
                mark
            }
        }
    }

    /// Reads day keys as profile-zone days, cut to the window.
    private struct DayReader {
        let window: ClosedRange<Date>
        let timeZone: TimeZone

        /// The days `first` through `last` (inclusive), from the first
        /// midnight to the one after the last, cut to the window; `nil` when
        /// they miss it or a key is not a calendar date.
        func span(from first: String, through last: String) -> ClosedRange<Date>? {
            guard let start = ProfileDay.startOfDay(forKey: first, timeZone: timeZone),
                  let end = ProfileDay.startOfDay(forKey: ProfileDay.key(last, addingDays: 1), timeZone: timeZone),
                  start < end, start < window.upperBound, end > window.lowerBound else { return nil }
            return max(start, window.lowerBound) ... min(end, window.upperBound)
        }
    }
}

/// The resolved marks of one chart (``ChartContextLayout/resolve(_:window:rangeDays:showCycle:timeZone:)``).
public struct ChartContextMarks: Equatable, Sendable {
    /// One dashed line per medication mark or watch notification, in the
    /// middle of its day.
    public struct Line: Equatable, Sendable, Identifiable {
        public let id: String
        public let at: Date
    }

    /// One faint wash per illness episode.
    public struct Span: Equatable, Sendable, Identifiable {
        public let id: String
        public let range: ClosedRange<Date>
    }

    /// One cycle phase on the ribbon along the floor of the plot.
    public struct PhaseSpan: Equatable, Sendable, Identifiable {
        public let id: Int
        public let range: ClosedRange<Date>
        public let phase: ChartContextCyclePhase.Phase
    }

    /// What a mark under the chart opens to.
    public enum Entry: Equatable, Sendable, Identifiable {
        case medication(ChartContextMedicationMark)
        case illness(ChartContextIllnessSpan)
        case hypertensionNotice(ChartContextHypertensionNotice)

        public var id: String {
            switch self {
            case let .medication(mark): "medication:\(mark.id)"
            case let .illness(span): "illness:\(span.id)"
            case let .hypertensionNotice(notice): "hypertension:\(notice.id)"
            }
        }

        public var isHypertensionNotice: Bool {
            if case .hypertensionNotice = self { return true }
            return false
        }

        public var isIllness: Bool {
            if case .illness = self { return true }
            return false
        }
    }

    /// A mark a person can open, at its instant on the window.
    public struct Anchor: Equatable, Sendable {
        public let at: Date
        public let entry: Entry
    }

    /// The marks that would sit closer than a fingertip apart share one
    /// place on the rail.
    public struct Group: Equatable, Sendable, Identifiable {
        /// Share of the window, `0` at its start, `1` at its end.
        public let position: Double
        public let entries: [Entry]

        public var id: String {
            entries.map(\.id).joined(separator: "|")
        }
    }

    public let window: ClosedRange<Date>
    public let lines: [Line]
    public let areas: [Span]
    public let phases: [PhaseSpan]
    /// In time order.
    public let anchors: [Anchor]
    /// Whether the window holds cycle phases at all (the switch shows).
    public let hasCycle: Bool

    /// Share of the window `date` stands at, `0 ... 1`.
    public func position(of date: Date) -> Double {
        let span = window.upperBound.timeIntervalSince(window.lowerBound)
        guard span > 0 else { return 0 }
        return min(max(date.timeIntervalSince(window.lowerBound) / span, 0), 1)
    }

    /// The rail's places on a plot `plotWidth` points wide: a mark less than
    /// `minimumGap` points after the first of a group joins it, as on the web.
    public func groups(plotWidth: Double, minimumGap: Double) -> [Group] {
        let gap = minimumGap / max(plotWidth, 1)
        var groups: [(position: Double, entries: [Entry])] = []
        for anchor in anchors {
            let position = position(of: anchor.at)
            if let last = groups.indices.last, position - groups[last].position < gap {
                groups[last].entries.append(anchor.entry)
            } else {
                groups.append((position, [anchor.entry]))
            }
        }
        return groups.map { Group(position: $0.position, entries: $0.entries) }
    }
}

// MARK: - Wording and links

/// The words of a mark, the web's `chartContext.*` messages, and where its
/// `href` leads in the app.
public enum ChartContextWording {
    /// What happened, in the record's own words ("Lisinopril: Dosis geändert
    /// auf 5 mg").
    public static func text(_ entry: ChartContextMarks.Entry, dayText: (String) -> String = ChartContextWording.dayText) -> String {
        switch entry {
        case let .illness(span):
            guard let end = span.end else {
                return String(localized: "chartContext.illnessOpen \(span.label)")
            }
            return String(localized: "chartContext.illness \(span.label) \(dayText(end))")
        case let .medication(mark):
            return medicationText(mark)
        case .hypertensionNotice:
            return String(localized: "Hypertension notification")
        }
    }

    private static func medicationText(_ mark: ChartContextMedicationMark) -> String {
        let name = mark.name
        let dose = mark.dose.flatMap { $0.isEmpty ? nil : MedicationDoseText.shown($0) }
        switch mark.kind {
        case .start:
            if mark.estimated { return String(localized: "chartContext.startEstimated \(name)") }
            if let dose { return String(localized: "chartContext.startDose \(name) \(dose)") }
            return String(localized: "chartContext.start \(name)")
        case .doseChange:
            if let dose { return String(localized: "chartContext.doseChange \(name) \(dose)") }
            return String(localized: "chartContext.doseChangeBare \(name)")
        case .stop:
            return String(localized: "chartContext.stop \(name)")
        case .pause:
            return String(localized: "chartContext.pause \(name)")
        case .resume:
            return String(localized: "chartContext.resume \(name)")
        }
    }

    /// The day a mark names: its own, for an illness its first.
    public static func day(_ entry: ChartContextMarks.Entry) -> String {
        switch entry {
        case let .medication(mark): mark.date
        case let .illness(span): span.start
        case let .hypertensionNotice(notice): notice.date
        }
    }

    /// A day key as a date, read as that calendar day (its UTC anchor, so no
    /// zone moves it); the key itself if it is no date. The screen hands in
    /// the person's own date format instead.
    public static func dayText(_ key: String) -> String {
        guard let anchor = ProfileDay.anchor(forKey: key) else { return key }
        let style = Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: TimeZone(identifier: "UTC") ?? .gmt)
        return anchor.formatted(style)
    }

    /// What VoiceOver reads for one place on the rail: every mark there,
    /// day first ("12. Nov. 2026, Lisinopril begonnen; ...").
    public static func spoken(_ entries: [ChartContextMarks.Entry], dayText: (String) -> String = ChartContextWording.dayText) -> String {
        entries.map { "\(dayText(day($0))), \(text($0, dayText: dayText))" }.joined(separator: "; ")
    }

    /// The app page behind a mark's `href`: a medication
    /// (`/medications/{id}`, also with `?tab=history`) or an illness episode
    /// (`/illness/{id}`). `nil` for anything else, which then opens nothing.
    public static func link(for entry: ChartContextMarks.Entry) -> RelatedLink? {
        let href: String
        let label: String
        switch entry {
        case let .medication(mark):
            href = mark.href
            label = mark.name
        case let .illness(span):
            href = span.href
            label = span.label
        case .hypertensionNotice:
            // The sentence beside it says all there is; no record behind it.
            return nil
        }
        guard let target = target(href: href) else { return nil }
        return RelatedLink(kind: target.kind, recordID: target.id, label: label, date: day(entry))
    }

    /// The kind and id an `href` names, if the app has a page for it.
    public static func target(href: String) -> (kind: RelatedLink.Kind, id: String)? {
        guard href.hasPrefix("/"), !href.hasPrefix("//"),
              let components = URLComponents(string: href) else { return nil }
        let parts = components.path.split(separator: "/").map(String.init)
        guard parts.count == 2, isRecordID(parts[1]) else { return nil }
        switch parts[0] {
        case "medications": return (.medication, parts[1])
        case "illness": return (.conditionEpisode, parts[1])
        default: return nil
        }
    }

    /// A record id as the server mints them: letters, digits, `-` and `_`.
    private static func isRecordID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 128 && id.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" || $0 == "_"
        }
    }
}
