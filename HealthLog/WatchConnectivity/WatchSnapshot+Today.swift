import Foundation

public extension WatchSnapshot {
    /// Longest a snapshot may stand in for "today" on the wrist. Same value as
    /// the phone widget's compliance rule.
    static let todayMaxAge: TimeInterval = 24 * 60 * 60

    /// `true` when this snapshot no longer describes today: minted on an
    /// earlier local day, or more than ``todayMaxAge`` ago. The watch then
    /// shows neither the counts nor actionable doses, because a tap would book
    /// a slot of a day that is over.
    func isStaleForToday(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        if !calendar.isDate(generatedAt, inSameDayAs: now) { return true }
        return now.timeIntervalSince(generatedAt) > Self.todayMaxAge
    }

    /// Longest the complication trusts the snapshot's next dose. Mirror of
    /// `WidgetTimelinePolicy.nextDoseStaleThreshold`.
    static let nextDoseMaxAge: TimeInterval = 16 * 60 * 60

    /// **#366 (F9) — the doses of the local day of `now`.** Today's while
    /// the snapshot is from today; after midnight the ones the phone sent
    /// ahead, for as long as the snapshot is trusted to name a dose. `nil`
    /// when the watch does not know the day: an earlier day's doses never
    /// stand in for it (bughunt 5, M10). The one exception is an evening dose
    /// that is still open: it stays until its time is over, also when the
    /// day has turned.
    func doses(on now: Date, calendar: Calendar = .current) -> [Dose]? {
        if !isStaleForToday(now: now, calendar: calendar) {
            return doses.filter { $0.isFromDayBefore != true || now <= $0.nameableUntil }
        }
        guard now >= generatedAt, now.timeIntervalSince(generatedAt) <= Self.nextDoseMaxAge else { return nil }
        let today = calendar.startOfDay(for: now)
        let day = (doses + (extras?.upcomingDoses ?? [])).filter { dose in
            calendar.isDate(dose.scheduledAt, inSameDayAs: now)
                || (dose.scheduledAt < today && dose.isActionable && now <= dose.nameableUntil)
        }
        return day.isEmpty ? nil : day.sorted { $0.scheduledAt < $1.scheduledAt }
    }

    /// The moments ahead at which ``isStaleForToday(now:calendar:)`` can flip:
    /// the next local midnight and the end of ``todayMaxAge``. A screen left
    /// open re-evaluates there instead of showing yesterday's doses after
    /// midnight.
    func todayBoundaries(after now: Date = Date(), calendar: Calendar = .current) -> [Date] {
        let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
        let ageLimit = generatedAt.addingTimeInterval(Self.todayMaxAge)
        return [midnight, ageLimit].compactMap { $0 }.filter { $0 > now }.sorted()
    }
}
