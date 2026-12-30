import Foundation

// #370 — which rings "My rings" and "My overview" show on the Watch and
// what each one says. The rules are the phone widget's (`WidgetRingBoard`),
// read from the snapshot the phone sent. Pure, so the Watch tests check them
// without a widget.

extension WatchWidgetWords {
    /// The name of a ring the snapshot does not carry, and in the picker.
    func ringName(_ kind: WidgetRingKind) -> String {
        switch kind {
        case .health: String(localized: "watch.ring.name.health", bundle: bundle, locale: locale)
        case .sleep: String(localized: "watch.ring.name.sleep", bundle: bundle, locale: locale)
        case .readiness: String(localized: "watch.ring.name.readiness", bundle: bundle, locale: locale)
        case .recovery: String(localized: "watch.ring.name.recovery", bundle: bundle, locale: locale)
        case .medications: String(localized: "watch.ring.name.medications", bundle: bundle, locale: locale)
        case .cycle: String(localized: "watch.ring.name.cycle", bundle: bundle, locale: locale)
        // The phone sends no steps to the wrist and nothing offers them here.
        case .steps: kind.rawValue
        }
    }

    var today: String {
        String(localized: "watch.ring.today", bundle: bundle, locale: locale)
    }

    var lastNight: String {
        String(localized: "watch.ring.last_night", bundle: bundle, locale: locale)
    }

    /// In a line, after the name.
    var noRingValue: String {
        String(localized: "watch.ring.no_value", bundle: bundle, locale: locale)
    }

    var notToday: String {
        String(localized: "insights.derived.scoreRing.notToday", bundle: bundle, locale: locale)
    }
}

enum WatchRingBoard {
    /// The most rings the rectangle holds.
    static let maximum = 3

    /// The module a ring belongs to, `nil` for the health score.
    static func module(of kind: WidgetRingKind) -> String? {
        switch kind {
        case .sleep: "sleep"
        case .readiness, .recovery: "recovery"
        case .medications: "medications"
        case .cycle: "cycle"
        case .health, .steps: nil
        }
    }

    static func isOn(_ kind: WidgetRingKind, in snapshot: WatchSnapshot) -> Bool {
        module(of: kind).map(snapshot.isModuleOn) ?? true
    }

    /// What the picker offers: the health score always, the others as the
    /// phone sent them. The cycle is among them only for a person who has it
    /// on Home already.
    static func offered(_ snapshot: WatchSnapshot) -> [WidgetRingKind] {
        let known = Set((snapshot.extras?.rings ?? []).map(\.id))
        return WidgetRingKind.allCases.filter {
            $0 != .steps && isOn($0, in: snapshot) && ($0 == .health || known.contains($0.rawValue))
        }
    }

    /// The first three rings of the phone's Home, never the cycle. A person
    /// picks that one or it is not there.
    static func homeRings(_ snapshot: WatchSnapshot) -> [WidgetRingKind] {
        let offered = offered(snapshot)
        let home = (snapshot.extras?.rings ?? []).filter { $0.isOnHome != false }
            .compactMap { WidgetRingKind(rawValue: $0.id) }
            .filter { $0 != .cycle && offered.contains($0) }
        return home.isEmpty ? [.health] : Array(home.prefix(maximum))
    }

    /// The rings to draw. `chosen` is what the person picked, in order, empty
    /// for a widget nobody has set up: the round sizes then show the health
    /// score, as they always did.
    static func kinds(chosen: [String], isRectangle: Bool, snapshot: WatchSnapshot) -> [WidgetRingKind] {
        var seen = Set<WidgetRingKind>()
        let picked = chosen.compactMap(WidgetRingKind.init(rawValue:))
            .filter { $0 != .steps && isOn($0, in: snapshot) && seen.insert($0).inserted }
        if !picked.isEmpty { return Array(picked.prefix(isRectangle ? maximum : 1)) }
        return isRectangle ? homeRings(snapshot) : [.health]
    }

    /// One ring at the moment of `frame`, whose dose state the ring of the
    /// medications follows.
    static func item(
        _ kind: WidgetRingKind, snapshot: WatchSnapshot, frame: WatchDoseFrame, words: WatchWidgetWords = .init()
    ) -> WidgetRingItem {
        let sent = snapshot.extras?.rings?.first { $0.id == kind.rawValue }
        let now = frame.date
        switch kind {
        case .health:
            // The one score every widget of the face shows.
            if let score = snapshot.healthScore {
                return health(score, name: sent?.shortName, now: now, words: words)
            }
        case .medications:
            return medications(sent, snapshot: snapshot, frame: frame, words: words)
        case .sleep, .readiness, .recovery, .cycle, .steps:
            break
        }
        return ring(kind, sent, snapshot: snapshot, now: now, words: words)
    }

    /// The content of the round sizes.
    static func content(
        _ kind: WidgetRingKind, snapshot: WatchSnapshot, frame: WatchDoseFrame, words: WatchWidgetWords = .init()
    ) -> WidgetRingContent {
        let item = item(kind, snapshot: snapshot, frame: frame, words: words)
        switch kind {
        case .health where item.value == nil && snapshot.healthScore == nil:
            return WatchWidgetContent.score(nil, now: frame.date, words: words)
        case .medications:
            // Without a band it looks like the ring of the dose widget.
            return WidgetRingContent(
                symbol: item.symbol, bandSymbol: nil, value: item.value ?? "", fraction: item.fraction,
                tone: item.tone.band == nil ? nil : item.tone, spoken: item.spoken
            )
        default:
            return WidgetRingContent(item)
        }
    }

    // MARK: The three kinds of ring

    private static func health(
        _ score: WatchSnapshot.HealthScoreGlance, name: String?, now: Date, words: WatchWidgetWords
    ) -> WidgetRingItem {
        let day = score.asOf.flatMap { WatchValueDate.shortDay($0, at: now, calendar: words.calendar, locale: words.locale) }
        return number(
            .health, name: name ?? words.ringName(.health), value: String(score.score), fraction: score.fraction,
            band: score.signalBand, oldDay: day, words: words
        )
    }

    /// The count of the day, as the dose widget set to it has it, with the
    /// symbol and the sentence of the next dose. While a tap waits for the
    /// phone, or was never answered, the symbol says so: the words name the
    /// dose after it.
    static func doseRing(_ frame: WatchDoseFrame, words: WatchWidgetWords) -> WidgetRingContent {
        let count = WatchWidgetContent.doseRing(frame, setting: .init(show: .taken), words: words)
        let line = WatchWidgetContent.dose(frame, words: words)
        let symbol = frame.isUnsure ? "exclamationmark.arrow.circlepath" : frame.isSending ? "arrow.triangle.2.circlepath" : line.symbol
        return WidgetRingContent(
            symbol: symbol, bandSymbol: nil, value: count.value, fraction: count.fraction, tone: nil, spoken: line.spoken
        )
    }

    /// Today's doses by the dose widget's own rule: the ring stays open while
    /// one is open, unknown or still being sent, and its symbol and its line
    /// say which. The server's band colours a finished day only, and only
    /// while the server counts what is counted here: neither count has the
    /// open dose of the evening before, so 2 of 2 can be green and not done.
    private static func medications(
        _ sent: WatchRing?, snapshot: WatchSnapshot, frame: WatchDoseFrame, words: WatchWidgetWords
    ) -> WidgetRingItem {
        let ring = doseRing(frame, words: words)
        let line = WatchWidgetContent.dose(frame, words: words)
        let value = ring.value.isEmpty ? nil : ring.value
        let isDone = frame.glance == .allDone && !frame.isSending && !frame.isUnsure
        let band = sent.flatMap { sent in
            isDone && sent.valueText == value && oldDay(of: sent, snapshot: snapshot, now: frame.date, words: words) == nil
                ? sent.band : nil
        }
        let waiting = frame.isUnsure ? words.openPhone : frame.isSending ? words.sending : nil
        return WidgetRingItem(
            kind: .medications,
            name: sent?.shortName ?? words.ringName(.medications),
            detail: line.inline,
            value: value,
            fraction: ring.fraction,
            tone: .resolve(serverBand: band, hasValue: value != nil),
            state: ring.symbol,
            isDetailPrivate: line.name != nil,
            spokenParts: [value, line.inline, waiting == line.inline ? nil : waiting]
        )
    }

    private static func ring(
        _ kind: WidgetRingKind, _ sent: WatchRing?, snapshot: WatchSnapshot, now: Date, words: WatchWidgetWords
    ) -> WidgetRingItem {
        let name = sent?.shortName ?? words.ringName(kind)
        guard let sent, sent.valueText != HLScoreRingTone.trackOnlyMark, !sent.valueText.isEmpty else {
            // Nothing to show, or the server took the number of an earlier day.
            let isOld = sent?.isStale == true
            let detail = isOld ? words.notToday : words.noRingValue
            return WidgetRingItem(
                kind: kind, name: name, detail: detail, value: nil, fraction: 0, tone: isOld ? .notToday : .empty,
                spokenParts: [detail]
            )
        }
        return number(
            kind, name: name, value: sent.valueText, fraction: sent.fraction, band: sent.band,
            oldDay: oldDay(of: sent, snapshot: snapshot, now: now, words: words), words: words
        )
    }

    /// A ring with a number. One of an earlier day stays, without its band
    /// and with its day (F13).
    private static func number(
        _ kind: WidgetRingKind, name: String, value: String, fraction: Double, band: String?, oldDay: String?, words: WatchWidgetWords
    ) -> WidgetRingItem {
        let band = oldDay == nil ? band : nil
        let tone = HLScoreRingTone.resolve(serverBand: band, hasValue: true)
        let when = oldDay ?? (kind == .sleep ? words.lastNight : words.today)
        return WidgetRingItem(
            kind: kind, name: name, detail: when, value: value, fraction: fraction, tone: tone, bandRaw: band, note: oldDay,
            spokenParts: [value, oldDay == nil ? WatchWidgetContent.spokenBand(tone) : words.notToday, when]
        )
    }

    /// The day of a ring that is not about today, `nil` for one that is.
    private static func oldDay(of ring: WatchRing, snapshot: WatchSnapshot, now: Date, words: WatchWidgetWords) -> String? {
        func short(_ date: Date?) -> String? {
            date.flatMap { WatchValueDate.shortDay($0, at: now, calendar: words.calendar, locale: words.locale) }
        }
        let rested = short(ring.day.flatMap { date(ofDay: $0, calendar: words.calendar) })
        if ring.isStale { return rested ?? words.notToday }
        // When it was read says whether it is about today, not what it rests
        // on: a readiness of this morning rests on the nights before.
        let read = ring.readDay ?? ring.day
        let readOn = read.map { date(ofDay: $0, calendar: words.calendar) } ?? snapshot.generatedAt
        return short(readOn).map { rested ?? $0 }
    }

    /// "2026-12-23" as noon of that day.
    static func date(ofDay day: String, calendar: Calendar) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }
}
