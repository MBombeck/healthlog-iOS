import Foundation

/// **M9 (Bughunt 3) — the low-stock trigger the web and the server push use.**
///
/// The server sends `runwayDays` but no flag. Web card and the daily low-stock
/// job both compare it against
/// `max(lowStockRunwayDays, reorderLeadDays + cadenceIntervalDays)`
/// (`src/lib/medications/supply-runway.ts`, `lowStockTriggerDays`), so a
/// weekly injection warns before its last dose and a daily tablet with the
/// default lead of 10 days warns at 11, not 7. The app compared against the
/// bare floor and warned later than the push it had just received.
///
/// The dose interval is `ceil(1 / doses per day)`, the same rate estimate as
/// the server's `estimateDailyDoseCount`, read off the decoded cadences; it
/// never narrows the person's own floor.
///
/// Server 1.50.0 publishes the trigger itself (`lowStockTriggerDays`, feature
/// key `medication.low-stock-trigger`). While the key is listed the app takes
/// that value and computes nothing; its `null` means the alert is off or
/// nothing is taken on a cadence, so nothing warns. Without the key (1.49 and
/// older) the mirrored formula below runs exactly as before.
enum MedicationLowStockTrigger {
    /// The server default for a lead nobody set
    /// (`DEFAULT_REORDER_LEAD_DAYS`).
    static let defaultLeadDays = 10

    /// The trigger for `medication`, or `nil` when the alert is off.
    /// `serverTriggerOffered` is whether the server lists
    /// `medication.low-stock-trigger`.
    static func triggerDays(
        for medication: Medication,
        floor: Int?,
        accountLeadDays: Int?,
        serverTriggerOffered: Bool = ServerFeatureKeys.isOpen(.lowStockTrigger)
    ) -> Int? {
        if serverTriggerOffered { return medication.lowStockTriggerDays }
        guard let floor else { return nil }
        let lead = medication.reorderLeadDays ?? accountLeadDays ?? defaultLeadDays
        guard let interval = cadenceIntervalDays(medication.schedule.entries) else { return floor }
        return max(floor, lead + interval)
    }

    /// One dose interval in whole days, `nil` without a consuming cadence.
    static func cadenceIntervalDays(_ entries: [ScheduleEntry]) -> Int? {
        let perDay = entries.reduce(0.0) { $0 + dosesPerDay($1) }
        guard perDay > 0 else { return nil }
        return Int((1 / perDay).rounded(.up))
    }

    /// Approximate doses per day for one row (`scheduleDailyDoseCount`).
    static func dosesPerDay(_ entry: ScheduleEntry) -> Double {
        let times = Double(max(1, entry.effectiveTimes.count))
        switch entry.cadence {
        case .asNeeded, .oneShot:
            return 0
        case .daily:
            return times
        case let .weekdays(days):
            return times * Double(max(1, days.count)) / 7
        case let .everyNWeeks(interval, days):
            return times * Double(max(1, days.count)) / Double(7 * max(1, interval))
        case .monthly:
            return times / 30
        case let .everyNMonths(interval, _):
            return times / Double(30 * max(1, interval))
        case .yearly:
            return times / 365
        case let .rolling(intervalDays):
            return times / Double(max(1, intervalDays))
        case let .cyclic(weeksOn, weeksOff):
            // Doses fall only in the on weeks; without an off week every day.
            guard weeksOn > 0, weeksOff > 0 else { return times }
            return times * Double(weeksOn) / Double(weeksOn + weeksOff)
        case let .legacy(days, intervalWeeks):
            let perWeek = Double(days.map { $0.isEmpty ? 7 : $0.count } ?? 7)
            return times * perWeek / Double(7 * max(1, intervalWeeks))
        }
    }
}
