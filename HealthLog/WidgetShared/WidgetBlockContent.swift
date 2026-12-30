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
    /// `hiddenName` stands in for a name that is private itself.
    static func make(name: String, parts: [String?], hiddenName: String? = nil) -> WidgetSpokenLabel {
        let said = parts.compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
        return WidgetSpokenLabel(full: said.isEmpty ? name : "\(name): \(said)", hidden: hiddenName ?? name)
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
    /// The day of a reading that is not from today ("yesterday"), for a line
    /// without room for ``taken``.
    var day: String?
    /// The same day where even ``day`` would be cut ("Tue", "11/18/25").
    var shortDay: String?
    /// The same day for the circle, where even the date has no room for its
    /// year ("Tue", "11/18", "2025").
    var circleDay: String?
    /// Set for a metric the person named: ``title`` is private like the value,
    /// and this general name is what VoiceOver says while both are hidden.
    var generalTitle: String?
    /// A mood: its face says more in a circle than its word does.
    var symbolIsValue = false

    var isTitlePrivate: Bool {
        generalTitle != nil
    }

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
        .make(name: title, parts: [valueWithUnit, taken], hiddenName: generalTitle)
    }

    /// The value for a line of its own: an old one names its day.
    var valueLine: String {
        [valueWithUnit, day].compactMap(\.self).joined(separator: ", ")
    }

    /// ``valueLine`` for the narrowest line: a cut date could be read wrong.
    var shortValueLine: String {
        [valueWithUnit, shortDay ?? day].compactMap(\.self).joined(separator: ", ")
    }

    /// What stands along the bezel under the value in the corner.
    var cornerLine: String {
        if symbolIsValue { return "\(title) \(valueLine)" }
        if let day { return "\(title), \(day)" }
        return unit.isEmpty ? title : "\(title) \(unit)"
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

/// What a reading block says without a reading (#369). A chosen metric
/// keeps its name and its symbol, so it is plain which one is missing.
struct WidgetReadingEmpty: Equatable, Sendable {
    /// "No measurements yet", "No value yet", "Mood is switched off".
    let text: String
    /// The chosen metric; `nil` while the widget follows the last reading.
    var title: String?
    var symbol = WidgetValueChoice.emptySymbol
    /// As ``WidgetReadingContent/generalTitle``.
    var generalTitle: String?

    var line: String {
        title.map { "\($0): \(text)" } ?? text
    }

    var spoken: WidgetSpokenLabel {
        guard let title else { return .make(name: text, parts: []) }
        return .make(name: title, parts: [text], hiddenName: generalTitle)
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

    /// ``day(for:now:calendar:locale:)`` of a reading that is not from today,
    /// else `nil`: only an old value has to say when it is from.
    static func earlierDay(for recordedAt: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String? {
        let date = min(recordedAt, now)
        guard !calendar.isDate(date, inSameDayAs: now) else { return nil }
        return day(for: date, now: now, calendar: calendar, locale: locale)
    }

    /// The day of a reading that is not from today in the fewest characters:
    /// its weekday within a week, then the date in digits.
    static func shortDay(for recordedAt: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String? {
        let date = min(recordedAt, now)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        guard days > 0 else { return nil }
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        return days < 7
            ? date.formatted(style.weekday(.abbreviated))
            : date.formatted(style.day().month(.defaultDigits).year(.twoDigits))
    }

    /// ``shortDay(for:now:calendar:locale:)`` for the circle: the date without
    /// its year, or the year alone once the date would leave it open.
    static func circleDay(for recordedAt: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String? {
        let date = min(recordedAt, now)
        let start = calendar.startOfDay(for: date)
        let days = calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: now)).day ?? 0
        guard days >= 7 else { return shortDay(for: date, now: now, calendar: calendar, locale: locale) }
        let months = calendar.dateComponents([.month], from: start, to: now).month ?? 0
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        return months < 11 ? date.formatted(style.day().month(.defaultDigits)) : date.formatted(style.year())
    }

    /// The day of a reading as a word: "today", "yesterday", then its date.
    static func day(for recordedAt: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let date = min(recordedAt, now)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        guard days > 1 else {
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = locale
            formatter.dateTimeStyle = .named
            return formatter.localizedString(from: DateComponents(day: -days))
        }
        // An older one never carries a clock time, so its day is all there is.
        return text(for: date, now: now, calendar: calendar, locale: locale) { _ in "" }
    }
}

/// A clock for the few points inside a ring: "8:00" with "PM" small above it,
/// so the evening dose never reads as the morning one. A 24-hour clock has no
/// second part.
struct WidgetRingClock: Equatable, Sendable {
    let time: String
    let dayPeriod: String?

    /// The numbers are the time, and the word before or after them the part of
    /// the day, in whatever language: Chinese has more of them than two.
    init(_ clock: String) {
        guard let first = clock.firstIndex(where: \.isNumber), let last = clock.lastIndex(where: \.isNumber) else {
            time = clock
            dayPeriod = nil
            return
        }
        let word = (clock[..<first] + clock[clock.index(after: last)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        time = String(clock[first ... last])
        dayPeriod = word.isEmpty ? nil : word
    }
}

extension WidgetReadingAge {
    /// A time ahead: the clock for one of today, "Tomorrow 08:00" for one of
    /// the next day. Further ahead no widget looks.
    static func ahead(
        _ date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current, clock: (Date) -> String
    ) -> String {
        guard !calendar.isDate(date, inSameDayAs: now) else { return clock(date) }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.dateTimeStyle = .named
        formatter.formattingContext = .beginningOfSentence
        return "\(formatter.localizedString(from: DateComponents(day: 1))) \(clock(date))"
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
    /// "As of 04:00" for a dose whose state is too old to call it open. Every
    /// form says it, also where there is no room for ``detail``.
    var oldState: String?
    let spoken: WidgetSpokenLabel

    /// An open dose.
    /// `spokenName` where the line says "3 medications" and VoiceOver can name
    /// them.
    static func open(
        title: String, symbol: String, time: String, name: String, spokenName: String? = nil, dose: String = "",
        detail: String? = nil, oldState: String? = nil
    ) -> WidgetDoseContent {
        WidgetDoseContent(
            symbol: symbol, headline: .time(time), name: name, dose: dose.isEmpty ? nil : dose, detail: detail, oldState: oldState,
            spoken: .make(name: title, parts: [spokenName ?? name, dose, time, detail])
        )
    }

    /// No dose to name.
    static func message(title: String, symbol: String, text: String, detail: String? = nil) -> WidgetDoseContent {
        WidgetDoseContent(
            symbol: symbol, headline: .message(text), name: nil, dose: nil, detail: detail,
            spoken: .make(name: title, parts: [text, detail])
        )
    }

    /// The one-line form. The time stands first, so a long name is what gets
    /// cut. An old state takes its place: the time alone would read as open.
    var inline: String {
        if let oldState { return [oldState, name].compactMap(\.self).joined(separator: ", ") }
        return switch headline {
        case let .time(time): name.map { "\(time) \($0)" } ?? time
        case let .message(text): text
        }
    }

    /// The text along the edge of a corner: the time or the sentence, and
    /// never what is taken. As in ``inline`` an old state takes its place.
    var corner: String {
        if let oldState { return oldState }
        return switch headline {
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
    /// Empty where the symbol says it all; the symbol then stands alone.
    let value: String
    let fraction: Double
    /// `nil` for a ring that is no score; it keeps the plain accent.
    let tone: HLScoreRingTone?
    let spoken: WidgetSpokenLabel
    /// Over the value: the day of a score that is not from today, or "PM" for
    /// the time of a dose.
    var note: String?

    /// A weekday leaves room for the symbol that says whose number this is; a
    /// date ("11/23") takes the line for itself.
    static func leavesRoomForSymbol(_ day: String) -> Bool {
        !day.contains(where: \.isNumber)
    }

    /// A score ring. The number and the band are the server's.
    static func score(
        _ score: Int?, band: String?, title: String, spoken: String, note: String? = nil
    ) -> WidgetRingContent {
        WidgetRingContent(
            symbol: "heart.fill",
            bandSymbol: HLScoreRingTone.resolve(serverBand: band, hasValue: score != nil).band == nil
                ? nil : WidgetTintPolicy.healthScoreBandSymbol(band: band),
            value: score.map(String.init) ?? missing,
            fraction: score.map { max(0, min(1, Double($0) / 100)) } ?? 0,
            tone: .resolve(serverBand: band, hasValue: score != nil),
            spoken: .make(name: title, parts: [spoken]),
            note: note
        )
    }

    /// The next dose in today's ring (#368): its time, or the count or the
    /// symbol alone of the sentence that stands in its place.
    static func nextDose(
        symbol: String, time: WidgetRingClock?, count: String? = nil, fraction: Double, spoken: WidgetSpokenLabel
    ) -> WidgetRingContent {
        WidgetRingContent(
            symbol: symbol, bandSymbol: nil, value: time?.time ?? count ?? "", fraction: max(0, min(1, fraction)), tone: nil,
            spoken: spoken, note: time?.dayPeriod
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
            bandSymbol: nil,
            value: value, fraction: 0, tone: tone == nil ? nil : .neutral, spoken: spoken
        )
    }

    /// The band's shape beside the ring's own symbol, only where its colour is
    /// gone. It never stands in for the symbol: with several rings to choose
    /// from, that is what says which one this is.
    func bandMark(tint: WidgetTint) -> String? {
        tint.keepsStatusColor ? nil : bandSymbol
    }
}
