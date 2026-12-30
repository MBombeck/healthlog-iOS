import Foundation
import Synchronization

extension MedicationReminderClock {
    /// The account's zone, this device's, and the device's last trips.
    static var current: MedicationReminderClock {
        let device = TimeZone.current
        return MedicationReminderClock(
            account: ProfileTimeZoneBox.shared.current, device: device, travels: DeviceZoneHistory.travels(to: device)
        )
    }

    /// The first dose of `entry` that rings after `ring`, or `nil` when the
    /// schedule has none left. `context` is on the account's clock.
    ///
    /// The search starts where the account's clock reads what the phone reads
    /// at `ring`. West of home that lies back: this morning's slot has passed on
    /// the account's clock while the phone has yet to ring for it. Once the
    /// server's next due date (`serverNextDueAt`) has moved on to a later slot,
    /// the plan's own rule names it.
    ///
    /// A dose the phone flew past (``skippedDoses(after:entry:context:now:)``)
    /// takes its place among them by the moment it rings.
    func nextDose(
        after ring: Date,
        entry: ScheduleEntry,
        context: MedicationRecurrenceEngine.Context,
        now: Date
    ) -> Dose? {
        let regular = nextRegularDose(after: ring, entry: entry, context: context, now: now)
        guard let skipped = skippedDoses(after: ring, entry: entry, context: context, now: now).first else { return regular }
        guard let regular, regular.rings < skipped.rings else { return skipped }
        return regular
    }

    private func nextRegularDose(
        after ring: Date,
        entry: ScheduleEntry,
        context: MedicationRecurrenceEngine.Context,
        now: Date
    ) -> Dose? {
        let after = slot(ringing: ring)
        if after < now, context.serverNextDueAt.map({ $0 > now }) ?? true,
           let passed = MedicationRecurrenceEngine.nextOccurrence(after: after, entry: entry, context: context.withoutServerNextDue),
           passed.at <= now
        {
            return Dose(slot: passed.at, rings: rings(for: passed.at))
        }
        return MedicationRecurrenceEngine.nextOccurrence(after: after, entry: entry, context: context)
            .map { Dose(slot: $0.at, rings: rings(for: $0.at)) }
    }

    /// **The doses a flight east skipped, by the moment they ring instead.**
    ///
    /// Berlin's 08:00 dose, the phone lands in Bangkok at 10:00 local: 08:00 is
    /// over there, and at home it is 04:00. The search above starts after
    /// 10:00, so the dose was gone from every plan, a one-time one for good.
    /// It rings when it would have at home (``rings(for:)``), 14:00 in Bangkok.
    ///
    /// Empty without a trip in ``travels``: who lives away from the account's
    /// zone is reminded once, on the phone's clock.
    func skippedDoses(
        after ring: Date,
        entry: ScheduleEntry,
        context: MedicationRecurrenceEngine.Context,
        now: Date
    ) -> [Dose] {
        guard let arrival = travels.last?.at else { return [] }
        let end = slot(ringing: arrival)
        // No two zones are further apart than 26 hours.
        let span = end.addingTimeInterval(-27 * 60 * 60) ... end
        var slots = MedicationRecurrenceEngine.occurrences(in: span, entry: entry, context: context.withoutServerNextDue).map(\.at)
        if let due = context.serverNextDueAt, MedicationRecurrenceEngine.isSingleSlotCadence(entry.cadence, oneShot: context.oneShot) {
            // The server names one open slot; an earlier one still ahead on
            // its clock was taken before its time.
            if due > now { slots.removeAll { $0 > now && abs($0.timeIntervalSince(due)) >= 60 } }
            if span.contains(due), !slots.contains(where: { abs($0.timeIntervalSince(due)) < 60 }) { slots.append(due) }
        }
        return slots.map { Dose(slot: $0, rings: freeMoment(from: rings(for: $0), entry: entry, context: context)) }
            .filter { $0.rings > ring && $0.rings > arrival }
            .sorted { $0.rings < $1.rings }
    }

    /// `ring`, or the minute after it when another dose of the entry rings
    /// then: two reminders at one instant would be planned as one.
    private func freeMoment(from ring: Date, entry: ScheduleEntry, context: MedicationRecurrenceEngine.Context) -> Date {
        let there = slot(ringing: ring)
        let taken = MedicationRecurrenceEngine.occurrences(
            in: there.addingTimeInterval(-30) ... there.addingTimeInterval(30), entry: entry, context: context.withoutServerNextDue
        )
        return taken.isEmpty ? ring : ring.addingTimeInterval(60)
    }
}

extension MedicationRecurrenceEngine.Context {
    /// The same plan without the server's own next due date.
    var withoutServerNextDue: Self {
        Self(
            startsOn: startsOn, endsOn: endsOn, oneShot: oneShot, createdAt: createdAt,
            lastIntakeAt: lastIntakeAt, timeZone: timeZone
        )
    }
}

/// **When this phone last changed its zone**, kept over a restart: the first
/// plan after a flight is often made by a process that never knew the old zone.
///
/// The plan itself writes the change down. That moment, not the landing, is
/// when the reminders of the old zone stop and those of the new one begin.
enum DeviceZoneHistory {
    static let defaultsKey = "hl.medications.deviceZone"
    /// A dose skipped by a trip rings within 26 hours of it or not at all.
    static let memory: TimeInterval = 48 * 60 * 60

    private struct Stored: Codable, Equatable {
        var zone: TimeZone
        var travels: [MedicationReminderClock.Travel] = []
    }

    private static let gate = Mutex(())

    /// The trips that still matter at `now`, oldest first. Notes the change
    /// when `device` is not the zone of the last call.
    static func travels(
        to device: TimeZone, now: Date = .now, defaults: UserDefaults = .standard
    ) -> [MedicationReminderClock.Travel] {
        gate.withLock { _ in
            let known = defaults.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
            var stored = known ?? Stored(zone: device)
            if stored.zone.identifier != device.identifier {
                stored.travels.append(MedicationReminderClock.Travel(at: now, from: stored.zone))
                stored.zone = device
            }
            stored.travels.removeAll { abs(now.timeIntervalSince($0.at)) > memory }
            if stored != known, let data = try? JSONEncoder().encode(stored) {
                defaults.set(data, forKey: defaultsKey)
            }
            return stored.travels
        }
    }
}
