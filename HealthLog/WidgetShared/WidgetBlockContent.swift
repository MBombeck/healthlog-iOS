import Foundation

// What the small widget blocks show, as plain values. The iPhone and the Watch
// fill these from their own snapshots and hand them to the one set of views in
// `WidgetBlocks.swift`. Every word arrives ready to paint: each extension reads
// its own catalog. Foundation only, so the rules are tested without a widget.

/// What VoiceOver says for a block. While the person's setting hides private
/// values the numbers are redacted on screen, so they must not be spoken.
struct WidgetSpokenLabel: Equatable, Sendable {
    let full: String
    /// The part that names the block and nothing personal.
    let hidden: String

    func text(isHidden: Bool) -> String {
        isHidden ? hidden : full
    }

    /// "Blood pressure: 128/82 mmHg, yesterday 19:40". Empty parts are left out.
    static func make(name: String, parts: [String?]) -> WidgetSpokenLabel {
        let said = parts.compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
        return WidgetSpokenLabel(full: said.isEmpty ? name : "\(name): \(said)", hidden: name)
    }
}

// MARK: - Reading

/// One reading: its name, value, unit, and when it was taken.
struct WidgetReadingContent: Equatable, Sendable {
    /// The two halves of a blood pressure.
    struct Pair: Equatable, Sendable {
        let upper: String
        let lower: String
    }

    let title: String
    let symbol: String
    let value: String
    let unit: String
    /// When it was taken (``WidgetReadingAge``).
    let taken: String
    /// Set for a blood pressure: the circle paints it on two lines.
    let pair: Pair?

    init(kindRaw: String, title: String, symbol: String, value: String, unit: String, taken: String) {
        self.title = title
        self.symbol = symbol
        self.value = value
        self.unit = unit
        self.taken = taken
        pair = Self.pair(kindRaw: kindRaw, value: value)
    }

    var valueWithUnit: String {
        unit.isEmpty ? value : "\(value) \(unit)"
    }

    var spoken: WidgetSpokenLabel {
        .make(name: title, parts: [valueWithUnit, taken])
    }

    /// Splits "128/82" for a blood pressure. Any other kind, and a value that
    /// is not two numbers, stays on one line.
    static func pair(kindRaw: String, value: String) -> Pair? {
        guard kindRaw == "bloodPressure" else { return nil }
        let halves = value.split(separator: "/", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard halves.count == 2, halves.allSatisfy({ $0.first?.isNumber == true }) else { return nil }
        return Pair(upper: halves[0], lower: halves[1])
    }
}

/// When a reading was taken, as a clock time or a day. WidgetKit draws an
/// entry once and shows it for hours, so "5 minutes ago" would stand still and
/// be wrong; a time of day stays right.
enum WidgetReadingAge {
    static func text(
        for recordedAt: Date,
        now: Date,
        calendar: Calendar = .current,
        locale: Locale = .current,
        clock: (Date) -> String
    ) -> String {
        // A reading cannot lie in the future; a skewed stamp reads as now.
        let date = min(recordedAt, now)
        let day = calendar.startOfDay(for: date)
        let days = calendar.dateComponents([.day], from: day, to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case 0:
            return clock(date)
        case 1:
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = locale
            formatter.dateTimeStyle = .named
            return "\(formatter.localizedString(from: DateComponents(day: -1))) \(clock(date))"
        default:
            var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                .day().month(.abbreviated)
            if !calendar.isDate(date, equalTo: now, toGranularity: .year) { style = style.year() }
            return date.formatted(style)
        }
    }
}

// MARK: - Dose

/// The next dose, or the sentence that stands in its place.
struct WidgetDoseContent: Equatable, Sendable {
    enum Headline: Equatable, Sendable {
        /// The dose's time, the largest thing on the block.
        case time(String)
        /// "All done", "Open iPhone app".
        case message(String)
    }

    let symbol: String
    let headline: Headline
    let name: String?
    let dose: String?
    /// "2 of 3 taken", or the name under a sentence about the dose.
    let detail: String?
    let spoken: WidgetSpokenLabel

    /// An open dose.
    static func open(
        title: String, symbol: String, time: String, name: String, dose: String = "", detail: String? = nil
    ) -> WidgetDoseContent {
        WidgetDoseContent(
            symbol: symbol, headline: .time(time), name: name, dose: dose.isEmpty ? nil : dose, detail: detail,
            spoken: .make(name: title, parts: [name, dose, time, detail])
        )
    }

    /// No dose to name.
    static func message(title: String, symbol: String, text: String, detail: String? = nil) -> WidgetDoseContent {
        WidgetDoseContent(
            symbol: symbol, headline: .message(text), name: nil, dose: nil, detail: detail,
            spoken: .make(name: title, parts: [text, detail])
        )
    }

    /// The one-line form. The time stands first, so a long name is what gets cut.
    var inline: String {
        switch headline {
        case let .time(time): name.map { "\(time) \($0)" } ?? time
        case let .message(text): text
        }
    }

    /// The text along the edge of a corner: the time or the sentence, and
    /// never what is taken.
    var corner: String {
        switch headline {
        case let .time(text), let .message(text): text
        }
    }
}

// MARK: - Ring

/// A small ring with a number in it: the health score or today's doses.
struct WidgetRingContent: Equatable, Sendable {
    static let missing = "—"

    let symbol: String
    /// The band as a shape, for faces that drop the band's colour. `nil` for a
    /// ring that is no score.
    let bandSymbol: String?
    let value: String
    let fraction: Double
    /// `nil` for a ring that is no score; it keeps the plain accent.
    let tone: HLScoreRingTone?
    let spoken: WidgetSpokenLabel
    /// Drawn in place of the symbol: the day of a score that is not from today.
    var note: String?

    /// A score ring. The number and the band are the server's.
    static func score(
        _ score: Int?, band: String?, title: String, spoken: String, note: String? = nil
    ) -> WidgetRingContent {
        WidgetRingContent(
            symbol: "heart.fill",
            bandSymbol: WidgetTintPolicy.healthScoreBandSymbol(band: score == nil ? nil : band),
            value: score.map(String.init) ?? missing,
            fraction: score.map { max(0, min(1, Double($0) / 100)) } ?? 0,
            tone: .resolve(serverBand: band, hasValue: score != nil),
            spoken: .make(name: title, parts: [spoken]),
            note: note
        )
    }

    /// Today's doses. Unknown counts leave the ring empty, and a day without a
    /// dose planned has no "0/0".
    static func doses(
        taken: Int, scheduled: Int, fraction: Double, isKnown: Bool, title: String, spoken: String?
    ) -> WidgetRingContent {
        WidgetRingContent(
            symbol: isKnown ? "pills.fill" : "exclamationmark.arrow.circlepath",
            bandSymbol: nil,
            value: isKnown && scheduled > 0 ? "\(taken)/\(scheduled)" : missing,
            fraction: isKnown ? max(0, min(1, fraction)) : 0,
            tone: nil,
            spoken: .make(name: title, parts: [spoken])
        )
    }

    /// What the ring draws while private values are hidden: the arc and the
    /// band state the score as plainly as the number does.
    var hidden: WidgetRingContent {
        WidgetRingContent(
            symbol: symbol,
            bandSymbol: bandSymbol == nil ? nil : WidgetTintPolicy.healthScoreBandSymbol(band: nil),
            value: value, fraction: 0, tone: tone == nil ? nil : .neutral, spoken: spoken
        )
    }

    func symbol(tint: WidgetTint) -> String {
        tint.keepsStatusColor ? symbol : bandSymbol ?? symbol
    }
}
