import Foundation

/// **Which stored rhythms the app reads only in part** (#283).
///
/// The server takes rules the picker has no control for: several days of the
/// month, every third day, an end date. ``RRULE/parseCadence(_:)`` turns each
/// into the nearest ``Cadence``, which is enough to place the row but not to
/// write it back.
extension ScheduleEntry {
    /// The rule of `dto` when `cadence` does not say all of it.
    static func unreadRule(of dto: MedicationScheduleDTO, readAs cadence: Cadence) -> String? {
        switch cadence {
        case .oneShot, .asNeeded, .rolling:
            // The server reads no rule beside these.
            return nil
        case .cyclic:
            // The weeks on and off lie over a rhythm of their own.
            guard let inner = dto.rrule ?? weekdayRule(dto.daysOfWeek) else { return nil }
            return RRULE.isWhole(inner) && RRULE.parseCadence(inner) == .daily ? nil : inner
        case .legacy:
            // A rule nobody could read at all.
            return dto.rrule
        case .daily, .weekdays, .everyNWeeks, .monthly, .everyNMonths, .yearly:
            guard let rule = dto.rrule else { return nil }
            return RRULE.isWhole(rule) && hasControls(cadence) ? nil : rule
        }
    }

    /// The old weekday filter as a rule; `nil` without one.
    private static func weekdayRule(_ stored: String?) -> String? {
        let parsed = MedicationScheduleRecurrence.parse(stored)
        let days = Set(parsed.daysOfWeek.compactMap { Weekday(rawValue: $0) })
        if parsed.intervalWeeks > 1 { return RRULE.encode(.everyNWeeks(interval: parsed.intervalWeeks, days: days)) }
        return days.isEmpty || days.count == Weekday.allCases.count ? nil : RRULE.encode(.weekdays(days))
    }

    /// The picker goes to 52 weeks and 12 months, and names a weekday.
    private static func hasControls(_ cadence: Cadence) -> Bool {
        switch cadence {
        case let .everyNWeeks(interval, days): interval <= 52 && !days.isEmpty
        case let .everyNMonths(interval, _): interval <= 12
        default: true
        }
    }
}

extension RRULE {
    /// `true` when ``parseCadence(_:)`` keeps everything the rule says, so
    /// writing the cadence back gives the same rule.
    static func isWhole(_ rrule: String) -> Bool {
        guard let cadence = parseCadence(rrule), let written = encode(cadence) else { return false }
        return parts(rrule) == parts(written)
    }

    /// The rule's properties in a form two spellings of one rule share.
    private static func parts(_ rrule: String) -> [String: Set<String>] {
        var parts = parseProps(rrule).mapValues { value in
            Set(value.split(separator: ",").map { Int($0).map(String.init) ?? $0.uppercased() })
        }
        if parts["INTERVAL"] == ["1"] { parts["INTERVAL"] = nil }
        return parts
    }
}
