import Foundation

/// The iPhone's dose widget at one moment, as plain values, and what its small
/// sizes say of it (#368). The Watch has its own
/// (`WatchWidgetContent.swift`); both draw the shared blocks.
struct PhoneDoseContent: Equatable, Sendable {
    enum Show: Sendable {
        case next, taken
    }

    var show = Show.next
    /// The one medication the widget is set to.
    var medication: String?
    /// That medication is no longer in the account.
    var isMedicationGone = false
    var presentation = NextDosePresentation.empty
    var dose: WidgetSnapshot.NextDose?
    /// Every medication open at the time of ``dose``, that one first.
    var together: [String] = []
    /// The next dose while none is due.
    var ahead: WidgetSnapshot.NextDose?
    var counts: WidgetSnapshot.ComplianceSummary?
    /// A dose of today that is not named here has had its time and is neither
    /// taken nor skipped.
    var isStillOpen = false

    /// Every planned dose of today is taken. Only then a ring closes and a
    /// check mark stands for the day: "nothing due" at noon says nothing about
    /// the evening.
    var isDayDone: Bool {
        guard presentation != .stale, !isStillOpen, let counts, counts.scheduled > 0 else { return false }
        return counts.taken >= counts.scheduled
    }

    static let stale = "exclamationmark.arrow.circlepath"
    private static let nothing = "calendar"

    var symbol: String {
        if isMedicationGone { return "pills" }
        switch presentation {
        case .stale: return Self.stale
        case .settled(queued: true): return "clock.badge.checkmark"
        case .settled(queued: false): return "checkmark.circle.fill"
        case .open: return "pills.fill"
        case .empty: return isDayDone ? "checkmark.circle" : ahead == nil && !isStillOpen ? Self.nothing : "pills"
        }
    }

    /// The words out of the widget's own catalog, and its clock.
    struct Words: Sendable {
        var nextDose: String
        var takenToday: String
        var openApp: String
        var nothingDue: String
        var stillOpen: String
        /// "Another dose is still open", beside one that is named.
        var anotherOpen: String
        var recorded: String
        var queued: String
        var medicationGone: String
        var count: @Sendable (_ medications: Int) -> String
        /// "2 more", beside the one dose the button is for.
        var more: @Sendable (_ medications: Int) -> String
        /// "due at 20:00".
        var due: @Sendable (Date) -> String
        var overdue: String
        /// "overdue since 08:00", of the time in ``PhoneDoseContent/clock(_:at:words:)``.
        var overdueSince: @Sendable (String) -> String
        /// "Wed", before the time of a dose that is not of this day.
        var weekday: @Sendable (Date) -> String = { $0.formatted(Date.FormatStyle(timeZone: .person).weekday(.abbreviated)) }
        var taken: @Sendable (_ taken: Int, _ of: Int) -> String
        var clock: @Sendable (Date) -> String
        /// The same for the few points inside the ring.
        var ringClock: @Sendable (Date) -> WidgetRingClock
        /// "Tomorrow 08:00" for a dose of the next day, the clock alone today.
        var when: @Sendable (_ date: Date, _ now: Date) -> String
    }

    /// The line of the Lock Screen.
    func line(at now: Date, words: Words) -> WidgetDoseContent {
        let title = show == .taken ? words.takenToday : words.nextDose
        if isMedicationGone { return .message(title: title, symbol: symbol, text: words.medicationGone) }
        if presentation == .stale { return .message(title: title, symbol: symbol, text: words.openApp, detail: medication) }
        if show == .taken { return takenLine(title: title, at: now, words: words) }
        guard let dose else {
            // A finished day says so. A check mark beside tomorrow's time would
            // read as that dose taken.
            if isDayDone {
                return .message(
                    title: title, symbol: symbol, text: restText(words),
                    detail: ahead.map { "\(words.when($0.scheduledAt, now)) \($0.medicationName)" } ?? medication
                )
            }
            // As on the Watch: a dose of tomorrow never hides one of today.
            guard let ahead = namedAhead(at: now) else {
                return .message(
                    title: title, symbol: symbol, text: restText(words), detail: openCount(words) ?? medication
                )
            }
            return .open(
                title: title, symbol: symbol, time: words.when(ahead.scheduledAt, now), name: ahead.medicationName, dose: ahead.doseText,
                detail: openNote(words)
            )
        }
        // The sentence takes the place of the time, so a settled dose never
        // reads as one still to take.
        if case let .settled(queued) = presentation {
            return .message(
                title: title, symbol: symbol, text: queued ? words.queued : words.recorded,
                detail: isStillOpen ? words.anotherOpen : dose.medicationName
            )
        }
        let isBundle = together.count > 1
        return .open(
            title: title, symbol: symbol, time: clock(dose, at: now, words: words),
            name: isBundle ? words.count(together.count) : dose.medicationName,
            // With the names hidden each of them is the same neutral label.
            spokenName: isBundle && Set(together).count > 1 ? together.joined(separator: ", ") : nil,
            dose: isBundle ? "" : dose.doseText,
            detail: Self.joined([dose.isOverdue(at: now) ? words.overdue : nil, openNote(words)])
        )
    }

    /// The sentence of a moment without a dose to name, one for every size: a
    /// finished day says so and is not just "nothing due".
    func restText(_ words: Words) -> String {
        if isDayDone, let counts { return words.taken(counts.taken, counts.scheduled) }
        return isStillOpen ? words.stillOpen : words.nothingDue
    }

    /// The line under the name on the Home Screen. The button beside it is for
    /// that one dose, so the others of its time are "2 more", not the sum.
    /// Past its grace a dose is overdue and can still be taken.
    func dueLine(_ dose: WidgetSnapshot.NextDose, at now: Date, words: Words) -> String {
        let time = dose.isOverdue(at: now) ? words.overdueSince(clock(dose, at: now, words: words)) : words.due(dose.scheduledAt)
        return Self.joined([time, together.count > 1 ? words.more(together.count - 1) : nil, openNote(words)]) ?? time
    }

    /// "08:00", and "Wed 08:00" for a dose of an earlier day: one of a week can
    /// be taken for days.
    private func clock(_ dose: WidgetSnapshot.NextDose, at now: Date, words: Words) -> String {
        let time = words.clock(dose.scheduledAt)
        guard dose.scheduledAt < now, !Calendar.person.isDate(dose.scheduledAt, inSameDayAs: now) else { return time }
        return "\(words.weekday(dose.scheduledAt)) \(time)"
    }

    private static func joined(_ parts: [String?]) -> String? {
        let said = parts.compactMap(\.self)
        return said.isEmpty ? nil : said.joined(separator: ", ")
    }

    /// Beside a dose that is named, that it is not the only open one: a later
    /// dose never stands alone while an earlier one waits. The count of the
    /// day, or the sentence where there is no count of this day.
    func openNote(_ words: Words) -> String? {
        isStillOpen ? openCount(words) ?? words.anotherOpen : nil
    }

    /// "1 of 2 taken" while an earlier dose is open, `nil` otherwise.
    func openCount(_ words: Words) -> String? {
        guard isStillOpen, let counts, counts.scheduled > 0 else { return nil }
        return words.taken(counts.taken, counts.scheduled)
    }

    /// The dose to come that may stand in the place of the next one.
    private func namedAhead(at now: Date) -> WidgetSnapshot.NextDose? {
        guard !isDayDone, let ahead, !isStillOpen || Calendar.person.isDate(ahead.scheduledAt, inSameDayAs: now) else { return nil }
        return ahead
    }

    private func takenLine(title: String, at now: Date, words: Words) -> WidgetDoseContent {
        guard let counts else { return .message(title: title, symbol: Self.stale, text: words.openApp, detail: medication) }
        guard counts.scheduled > 0 else {
            return .message(title: title, symbol: Self.nothing, text: words.nothingDue, detail: medication)
        }
        let open = presentation.isSettled ? nil : dose
        let next = (open ?? namedAhead(at: now)).map { "\(words.when($0.scheduledAt, now)) \($0.medicationName)" }
        return .message(
            title: title, symbol: isDayDone ? "checkmark.circle" : "pills", text: words.taken(counts.taken, counts.scheduled),
            detail: next ?? medication
        )
    }

    /// The circle of the Lock Screen: today's doses around the time of the
    /// next one, or around their count.
    func ring(at now: Date, words: Words) -> WidgetRingContent {
        let line = line(at: now, words: words)
        guard !isMedicationGone, presentation != .stale else {
            return .nextDose(symbol: line.symbol, time: nil, fraction: 0, spoken: line.spoken)
        }
        let planned = counts.flatMap { $0.scheduled > 0 ? $0 : nil }
        // As on the Watch: an open day never looks closed.
        let fraction = isDayDone ? 1 : min(planned?.fraction ?? 0, 0.85)
        if show == .taken {
            let count = planned.map { "\($0.taken)/\($0.scheduled)" }
            return .nextDose(symbol: line.symbol, time: nil, count: count, fraction: fraction, spoken: line.spoken)
        }
        // An earlier dose is open, without a time to name: the count says so,
        // and never the time of the later one alone.
        let named = presentation.isSettled ? nil : dose ?? (isStillOpen ? nil : namedAhead(at: now))
        let count = dose == nil && isStillOpen ? planned.map { "\($0.taken)/\($0.scheduled)" } : nil
        return .nextDose(
            symbol: line.symbol, time: named.map { words.ringClock($0.scheduledAt) }, count: count, fraction: fraction,
            spoken: line.spoken
        )
    }
}

extension PhoneDoseContent {
    /// The picture of `moment`, for a widget with these settings. `snapshot`
    /// is the one the moment is from.
    init(
        _ moment: DoseMoment, of snapshot: WidgetSnapshot, at date: Date, show: Show = .next, medicationID: String? = nil,
        medication: String? = nil
    ) {
        self.init(
            show: show, medication: medicationID == nil ? nil : medication,
            isMedicationGone: medicationID.map { !snapshot.hasMedication($0) } ?? false,
            presentation: moment.presentation, dose: moment.dose, together: moment.together.map(\.medicationName),
            ahead: moment.ahead, counts: moment.glance == .unknown ? nil : snapshot.doseCounts(on: date),
            isStillOpen: moment.isAnotherOpen
        )
    }
}
