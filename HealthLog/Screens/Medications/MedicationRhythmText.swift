import Foundation

/// How often a schedule row doses, in words. Each rhythm by its own name: a
/// monthly injection once read "Täglich 08:00" on its page.
enum MedicationRhythmText {
    /// The line of one row: its rhythm, then its times. `nil` for an as-needed
    /// row, which has no plan.
    static func line(_ entry: ScheduleEntry) -> String? {
        guard entry.cadence != .asNeeded else { return nil }
        guard let own = own(entry) else {
            return MedicationPlanText.line(MedicationSchedule(entries: [entry]))
        }
        let times = ClockTimeText.list(entry.effectiveTimes)
        return times.isEmpty ? own : "\(own), \(times)"
    }

    /// The row's rhythm where ``MedicationPlanText`` has no words for it, the
    /// whole rule included where the app's own model keeps only part of it.
    static func own(_ entry: ScheduleEntry) -> String? {
        guard let rule = entry.unreadRule else { return own(entry.cadence) }
        guard case .cyclic = entry.cadence, let cycle = own(entry.cadence) else { return words(rule: rule) }
        return "\(cycle), \(words(rule: rule))"
    }

    /// The rhythms ``MedicationPlanText`` has no words for; `nil` for the
    /// daily and the weekly ones, which it says well.
    static func own(_ cadence: Cadence) -> String? {
        switch cadence {
        case let .everyNWeeks(interval, days) where interval > 4:
            // The plan model beside this one counts to four weeks.
            weekly(interval, days)
        case .daily, .weekdays, .everyNWeeks, .legacy, .oneShot, .asNeeded:
            nil
        case let .monthly(day):
            String(localized: "med.plan.rhythm.monthly \(day)")
        case let .everyNMonths(interval, day):
            String(localized: "med.plan.rhythm.everyNMonths \(interval) \(day)")
        case let .yearly(month, day):
            String(localized: "med.plan.rhythm.yearly \(dayOfYear(month: month, day: day))")
        case let .rolling(days):
            String(localized: "med.plan.rhythm.rolling \(days)")
        case let .cyclic(on, off):
            "\(String(localized: "med.plan.rhythm.weeksOn \(on)")), \(String(localized: "med.plan.rhythm.weeksOff \(off)"))"
        }
    }

    /// A stored rule in words. One this has no words for says so, instead of
    /// naming the part it knows.
    static func words(rule: String) -> String {
        var props = RRULE.parseProps(rule)
        let end = props.removeValue(forKey: "UNTIL")
        let custom = String(localized: "med.plan.rhythm.custom")
        guard let rhythm = words(props) else { return custom }
        guard let end else { return rhythm }
        guard let day = lastDay(end) else { return custom }
        return String(localized: "med.plan.rhythm.until \(rhythm) \(day)")
    }

    private static func words(_ props: [String: String]) -> String? {
        let rule = props.map { "\($0.key)=\($0.value)" }.joined(separator: ";")
        if RRULE.isWhole(rule), let cadence = RRULE.parseCadence(rule) { return own(cadence) ?? common(cadence) }
        guard let interval = Int(props["INTERVAL"] ?? "1") else { return nil }
        switch (props["FREQ"], Set(props.keys).subtracting(["FREQ", "INTERVAL"])) {
        case ("DAILY", []):
            return String(localized: "med.plan.rhythm.everyNDays \(interval)")
        case ("WEEKLY", []):
            return weekly(interval, [])
        case ("MONTHLY", ["BYMONTHDAY"]) where interval == 1:
            let days = (props["BYMONTHDAY"] ?? "").split(separator: ",").map { Int($0) ?? 0 }
            guard !days.isEmpty, days.allSatisfy({ (1 ... 31).contains($0) }) else { return nil }
            let list = Set(days).sorted().map { String(localized: "med.plan.rhythm.dayOfMonth \($0)") }
            return String(localized: "med.plan.rhythm.monthlyDays \(list.formatted(.list(type: .and)))")
        default:
            return nil
        }
    }

    /// The daily and weekly rhythms without their times.
    private static func common(_ cadence: Cadence) -> String? {
        switch cadence {
        case .daily: String(localized: "Daily")
        case let .weekdays(days): weekly(1, days)
        case let .everyNWeeks(interval, days): weekly(interval, days)
        default: nil
        }
    }

    private static func weekly(_ interval: Int, _ days: Set<Weekday>) -> String {
        let weeks = interval > 1 ? String(format: String(localized: "Every %d weeks"), interval) : String(localized: "Weekly")
        return days.isEmpty ? weeks : "\(weeks) \(MedicationPlanText.weekdayLabel(days))"
    }

    /// The day of an `UNTIL=20261231T215959Z`, in the person's zone.
    private static func lastDay(_ until: String) -> String? {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withYear, .withMonth, .withDay, .withTime, .withTimeZone]
        return format.date(from: until).map { HLDateFormat.date($0, style: .abbreviated) }
    }

    private static func dayOfYear(month: Int, day: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        // A leap year, so the 29th of February stands.
        let date = calendar.date(from: DateComponents(year: 2000, month: month, day: day)) ?? Date(timeIntervalSince1970: 0)
        return date.formatted(Date.FormatStyle(timeZone: .gmt).day().month(.wide))
    }
}

extension MedicationRhythmText {
    /// How often a row of a closed plan dosed. A rhythm the server could not
    /// read arrives with `rhythmUnreadable`; every other field may be `null`
    /// then, just like on a daily one, and "Daily" over an old weekly injection
    /// would be wrong. `nil` where the server says neither.
    static func closed(_ rhythm: MedicationPlanHistory.Rhythm) -> String? {
        let custom = String(localized: "med.plan.rhythm.custom")
        if rhythm.rhythmUnreadable == true { return String(localized: "med.plan.rhythm.unreadable") }
        switch rhythm.scheduleType {
        case "PRN":
            return String(localized: "meds.quick.asneeded.header")
        case "CYCLIC":
            guard let on = rhythm.cyclicOnWeeks, on > 0 else { return custom }
            return [own(.cyclic(weeksOn: on, weeksOff: max(0, rhythm.cyclicOffWeeks ?? 0))), calendar(rhythm)]
                .compactMap(\.self).joined(separator: ", ")
        default:
            return calendar(rhythm)
        }
    }

    /// The server's order of reading: days after the last dose, then the rule,
    /// then the old list of weekdays.
    private static func calendar(_ rhythm: MedicationPlanHistory.Rhythm) -> String? {
        if let days = rhythm.rollingIntervalDays { return own(.rolling(intervalDays: days)) }
        if let rule = rhythm.rrule { return words(rule: rule) }
        if let stored = rhythm.daysOfWeek {
            let parsed = MedicationScheduleRecurrence.parse(stored)
            return weekly(parsed.intervalWeeks, Set(parsed.daysOfWeek.compactMap { Weekday(rawValue: $0) }))
        }
        return rhythm.rhythmUnreadable == false ? String(localized: "Daily") : nil
    }
}

/// How a closed plan reads in the list of earlier ones.
enum MedicationPlanHistoryText {
    /// One line per row once the server names their rhythms, for two rows can
    /// have two; else ``times(_:)`` alone. A medication taken once has times
    /// and no rhythm.
    static func plan(_ revision: MedicationPlanHistory.Revision, oneShot: Bool) -> String {
        guard !oneShot, revision.entries.contains(where: { $0.rhythm != nil }) else { return times(revision) }
        let rows = revision.entries.sorted { ($0.timesOfDay.min() ?? "") < ($1.timesOfDay.min() ?? "") }
        var lines: [String] = []
        for row in rows {
            let alone = MedicationPlanHistory.Revision(
                id: revision.id, validFrom: revision.validFrom, validUntil: revision.validUntil, entries: [row]
            )
            let rhythm = row.rhythm.flatMap(MedicationRhythmText.closed)
            let line = [rhythm, row.timesOfDay.isEmpty && rhythm != nil ? nil : times(alone)].compactMap(\.self).joined(separator: ", ")
            if !lines.contains(line) { lines.append(line) }
        }
        return lines.joined(separator: "\n")
    }

    /// "08:00, 20:00", each time with its own dose where the rows had one. A
    /// time two rows shared on different days stands once.
    static func times(_ revision: MedicationPlanHistory.Revision) -> String {
        var parts: [(time: String, text: String)] = []
        for entry in revision.entries {
            let dose = entry.dose.map { MedicationDoseText.shown($0) }
            for time in entry.timesOfDay {
                let text = [ClockTimeText.wire(time), dose].compactMap(\.self).joined(separator: " ")
                if !parts.contains(where: { $0.text == text }) { parts.append((time, text)) }
            }
        }
        return parts.isEmpty ? String(localized: "med.plan.history.noTimes") : parts.sorted { $0.time < $1.time }.map(\.text)
            .joined(separator: ", ")
    }

    /// From its first day to the day it was changed.
    static func span(_ revision: MedicationPlanHistory.Revision) -> String {
        let from = HLDateFormat.date(revision.validFrom, style: .abbreviated)
        let until = HLDateFormat.date(revision.validUntil, style: .abbreviated)
        return from == until ? from : String(localized: "med.courses.range \(from) \(until)")
    }
}
