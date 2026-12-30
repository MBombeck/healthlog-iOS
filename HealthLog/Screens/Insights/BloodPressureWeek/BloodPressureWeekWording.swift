import Foundation

/// The words and figures of the blood pressure week, apart from the views.
/// Numbers, counts and times only: nothing here grades a value or names a
/// guideline.
enum BloodPressureWeekWording {
    static func part(_ part: BloodPressureWeek.Part) -> String {
        switch part {
        case .morning: String(localized: "insights.bpTimeOfDay.part.morning")
        case .evening: String(localized: "insights.bpTimeOfDay.part.evening")
        }
    }

    /// What VoiceOver says for a dot.
    static func state(_ state: BloodPressureWeek.Slot.State) -> String {
        switch state {
        case .upcoming: String(localized: "bpWeek.slot.upcoming")
        case .open: String(localized: "bpWeek.slot.open")
        case .one: String(localized: "bpWeek.slot.one")
        case .complete: String(localized: "bpWeek.slot.complete")
        case .missed: String(localized: "bpWeek.slot.missed")
        }
    }

    /// The line under a reading that does not count; `nil` for one that does.
    static func reason(_ reading: BloodPressureWeek.Reading) -> String? {
        guard !reading.counted else { return nil }
        return switch reading.reason {
        case .dayOne: String(localized: "bpWeek.reason.dayOne")
        case .extra: String(localized: "bpWeek.reason.extra")
        case .tooClose: String(localized: "bpWeek.reason.tooClose")
        case .outsidePair: String(localized: "bpWeek.reason.outsidePair")
        case .cuffless: String(localized: "bpWeek.reason.cuffless")
        case .duplicate: String(localized: "bpWeek.reason.duplicate")
        case .other: String(localized: "bpWeek.reason.other")
        case nil: String(localized: "bpWeek.reason.waiting")
        }
    }

    /// The day as the page's calendar names it: "Mi" over the dots, "Mittwoch"
    /// for VoiceOver. The key itself where it is no day.
    static func weekday(_ day: BloodPressureWeek.Day, abbreviated: Bool) -> String {
        CalendarDate.localDay(day.day).map { HLDateFormat.weekday($0, abbreviated: abbreviated) } ?? day.day
    }

    /// Beside the heading: the day of a running week, its first day before it
    /// begins, its span once it is over.
    static func position(_ week: BloodPressureWeek, now: Date = .now) -> String? {
        guard let first = week.days.first.flatMap({ CalendarDate.localDay($0.day) }),
              let last = week.days.last.flatMap({ CalendarDate.localDay($0.day) }) else { return nil }
        if week.status == .completed { return HLDateFormat.range(first, last, now: now) }
        if let today = week.currentDay { return String(localized: "bpWeek.day \(today) \(week.plannedDays)") }
        return String(localized: "bpWeek.startsOn \(HLDateFormat.weekday(first))")
    }

    /// Between midnight and 04:00 the day before still runs for the week, so
    /// "today" is yesterday's weekday and "tomorrow" the day that has just
    /// begun. The start sheet names it then; at every other hour `nil`.
    static func startAtNight(
        _ first: BloodPressureWeekStart.FirstDay,
        now: Date = .now,
        calendar: Calendar = ProfileDay.calendar()
    ) -> String? {
        guard calendar.component(.hour, from: now) < BloodPressureWeekStart.dayBegins,
              let day = calendar.date(byAdding: .day, value: first == .today ? -1 : 0, to: now),
              let local = CalendarDate.localDay(ProfileDay.key(for: day, timeZone: calendar.timeZone)) else { return nil }
        return String(localized: "bpWeek.startsOn \(HLDateFormat.weekday(local))")
    }

    /// "128/82" in the chosen unit, `nil` without a mean.
    static func pair(_ mean: BloodPressureWeek.Mean, units: UnitPreferences) -> String? {
        guard let systolic = mean.systolic, let diastolic = mean.diastolic else { return nil }
        return pair(systolic: systolic, diastolic: diastolic, units: units)
    }

    static func pair(systolic: Int, diastolic: Int, units: UnitPreferences) -> String {
        MetricValueFormatter.formatBloodPressure(systolic: Double(systolic), diastolic: Double(diastolic), units: units)
    }

    /// The value for readings at home and the topic with its sources.
    struct CitedReference: Equatable {
        let value: BloodPressureWeek.Reference
        let topic: MedicalSourceTopic
    }

    /// `nil` while the server names no source the app can open for the value:
    /// a medical value never stands without one (App Review 1.4.1).
    static func citedReference(_ reference: BloodPressureWeek.Reference?) -> CitedReference? {
        let topic = MedicalSourceTopic.homeBloodPressure
        guard let reference, let id = reference.citationId.flatMap(MedicalSourceID.init(rawValue:)),
              MedicalSourceCatalog.sources(for: topic).contains(where: { $0.id == id }) else { return nil }
        return CitedReference(value: reference, topic: topic)
    }

    /// One row of dots for VoiceOver: "Mittwoch beide Messungen, …".
    static func spokenRow(_ part: BloodPressureWeek.Part, days: [BloodPressureWeek.Day]) -> String {
        days.map { "\(weekday($0, abbreviated: false)) \(state($0.slot(part).state))" }.joined(separator: ", ")
    }
}
