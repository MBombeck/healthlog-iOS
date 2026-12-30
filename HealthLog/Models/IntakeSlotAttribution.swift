import Foundation

/// **Which scheduled dose a logged intake counts for, said before it is saved.**
///
/// The app had three ways to log an intake and asked this three ways: the free
/// log bound a skip to its own time and let the server guess for a take, the
/// card resolved a slot on its own, and the history offered "attribute to this
/// slot" only after the save. The one intake form (#191, server 1.49.0) reads
/// the answer off the chosen time, says it in words under the fields ("Counts
/// for the 08:00 dose") and the write carries it:
///
/// - a take within the on-time half-window of a slot counts for it
///   (`scheduledFor`, the server's canonical slot upsert);
/// - a take after a dose of the same day that is still open counts for it,
///   however late, and one up to six hours before a dose counts for that,
///   unless the person switches it off (`forceSlotInstant`);
/// - anything else, or a medication without dose times, is an extra dose
///   outside the schedule (no slot field);
/// - while the day's doses cannot be read, the take says nothing about a dose
///   and the server binds it by its time (``unresolved``);
/// - a skip always names the slot it skips, by the same rule as a take. Opened
///   from a certain dose the form skips that one (``IntakeFormDay``).
///
/// A mirror of the web's `intake-form/slot-attribution.ts`. Pure: the caller
/// hands in the calendar whose zone the time picker writes in.
public enum IntakeSlotAttribution: Equatable, Sendable {
    /// Within the on-time window: counts for the slot.
    case slot(Slot)
    /// Outside the on-time window, and the switch is on: counts as late.
    case late(Slot)
    /// An extra dose. `nearSlot` is the slot the take was near when the
    /// person switched the late count off, so the switch stays in view.
    case extra(nearSlot: Slot?)
    /// A skip of the slot meant.
    case skip(Slot)
    /// A skip with no slot to skip: none is open, or the next one is more than
    /// six hours ahead.
    case noSlot
    /// The day's doses are not known here: a take that names no slot and
    /// claims no extra dose either.
    case unresolved

    /// A dose time on the day of the chosen time.
    public struct Slot: Equatable, Sendable {
        /// The wall-clock dose time.
        public let time: TimeOfDay
        /// The instant of the dose time on that day.
        public let instant: Date
        /// Minutes between the chosen time and the slot, unsigned.
        public let gapMinutes: Double

        public init(time: TimeOfDay, instant: Date, gapMinutes: Double) {
            self.time = time
            self.instant = instant
            self.gapMinutes = gapMinutes
        }

        /// The dose time as minutes after midnight, for the hour-cycle aware clock.
        public var minutesAfterMidnight: Int {
            time.hour * 60 + time.minute
        }
    }

    /// How a take sits against the slot meant.
    public enum TakeClass: Equatable, Sendable {
        case exact
        case near
        case extra
    }

    /// The default on-time half-window in minutes (±1 h, the dose-window default).
    public static let onTimeMinutes: Double = 60
    /// Further ahead than this, or back into the evening before, a take is
    /// clearly its own extra dose. The server's
    /// `NEAR_SLOT_CEILING_MINUTES`, and the one place the app keeps it: the
    /// form, a tap without a time (``MedicationTapDose``) and the fields of a
    /// write (``DoseTakeRule``) read it here.
    public static let nearSlotCeilingMinutes: Double = 360

    // MARK: - Dose times

    /// Distinct dose times across the entries, sorted. An as-needed entry has
    /// none; an entry without times of day contributes its window start.
    public static func slotTimes(of entries: [ScheduleEntry]) -> [TimeOfDay] {
        var times = Set<TimeOfDay>()
        for entry in entries where entry.cadence != .asNeeded {
            times.formUnion(entry.effectiveTimes)
        }
        return times.sorted()
    }

    /// The medication's dose times; none for an as-needed medication.
    public static func slotTimes(of medication: Medication) -> [TimeOfDay] {
        medication.asNeeded ? [] : slotTimes(of: medication.schedule.entries)
    }

    /// A medication without dose times has no dose to skip, so the form
    /// offers Taken only.
    public static func offersSkip(for medication: Medication) -> Bool {
        !slotTimes(of: medication).isEmpty
    }

    // MARK: - The rule

    /// The instant of `time` on the local day of `day`.
    public static func slotInstant(on day: Date, at time: TimeOfDay, calendar: Calendar) -> Date? {
        calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: day)
    }

    /// ``resolve(takenAt:daySlots:skipped:countNear:)`` for dose times that
    /// fall on the day of `takenAt`.
    public static func resolve(
        takenAt: Date,
        times: [TimeOfDay],
        skipped: Bool,
        countNear: Bool,
        calendar: Calendar
    ) -> IntakeSlotAttribution {
        let slots = times.compactMap { time in
            slotInstant(on: takenAt, at: time, calendar: calendar).map { DaySlot(instant: $0, time: time) }
        }
        return resolve(takenAt: takenAt, daySlots: slots, skipped: skipped, countNear: countNear)
    }

    /// How a take sits against the dose it is for. One of the past is taken
    /// late, however late: how far back a dose may lie is for
    /// ``inReach(_:of:calendar:)`` to say.
    public static func classify(_ slot: Slot?, takenAt: Date) -> TakeClass {
        guard let slot else { return .extra }
        if slot.gapMinutes <= onTimeMinutes { return .exact }
        return slot.instant <= takenAt || slot.gapMinutes <= nearSlotCeilingMinutes ? .near : .extra
    }

    // MARK: - The day's slots, as the server lists them (#191, final)

    /// One slot the server will accept on the chosen day: a dose-history row
    /// with `kind: "slot"` that holds no take and no skip. `at` goes out as
    /// `forceSlotInstant` (or `scheduledFor`), `timeOfDay` is the label. The
    /// app never computes the cadence itself; an off day has no rows.
    public struct DaySlot: Equatable, Sendable {
        public let instant: Date
        public let time: TimeOfDay
        /// From this moment on the slot stands behind the others: a dose
        /// entered later is for it only when no other one is due or at most
        /// six hours ahead. For a slot from before the medication was added
        /// that is the moment it was added, for last evening's the end of the
        /// time it can be taken, as on the card. `nil`: never.
        public var yieldsFrom: Date?

        public init(instant: Date, time: TimeOfDay, yieldsFrom: Date? = nil) {
            self.instant = instant
            self.time = time
            self.yieldsFrom = yieldsFrom
        }
    }

    /// Every slot of a day a dose can still be recorded for: the open rows and
    /// the ones from before the medication was added (HealthLog #2279). Without
    /// those a dose taken on the minute went out as an extra one. Entered for a
    /// time after `addedAt` they stand behind (``DaySlot/yieldsFrom``).
    public static func openDaySlots(_ ledger: MedicationDoseHistoryEnvelope, addedAt: Date? = nil) -> [DaySlot] {
        let earlier = (ledger.earlierSlots ?? []).compactMap { slot in
            parseTime(slot.timeOfDay).map { DaySlot(instant: slot.at, time: $0, yieldsFrom: addedAt ?? .distantPast) }
        }
        return (openDaySlots(ledger.rows) + earlier).sorted { $0.instant < $1.instant }
    }

    /// The open slot rows of a day's ledger: `kind: "slot"`, not taken or
    /// skipped (by `state`, or by `status` on an older server).
    public static func openDaySlots(_ rows: [MedicationDoseHistoryRow]) -> [DaySlot] {
        rows.compactMap { row -> DaySlot? in
            guard row.kind == "slot" else { return nil }
            if let state = row.stateRaw?.lowercased() {
                guard state != "taken", state != "skipped" else { return nil }
            } else {
                switch row.status {
                case .takenOnTime, .takenLate, .skipped, .adHoc: return nil
                case .missed, .upcoming, nil: break
                }
            }
            let time = row.timeOfDay.flatMap(Self.parseTime) ?? TimeOfDay(hour: 0, minute: 0)
            return DaySlot(instant: row.at, time: time)
        }
        .sorted { $0.instant < $1.instant }
    }

    /// `H:mm`/`HH:mm` of a ledger label.
    static func parseTime(_ text: String) -> TimeOfDay? {
        let parts = text.split(separator: ":")
        guard parts.count >= 2, let hour = Int(parts[0]), let minute = Int(parts[1].prefix(2)),
              (0 ... 23).contains(hour), (0 ... 59).contains(minute) else { return nil }
        return TimeOfDay(hour: hour, minute: minute)
    }

    /// What to read for the doses of `day`: the day itself and the hours beside
    /// it that ``inReach(_:of:calendar:)`` may name.
    public static func window(for day: Date, calendar: Calendar) -> ClosedRange<Date>? {
        let start = calendar.startOfDay(for: day)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
        let reach = nearSlotCeilingMinutes * 60
        return start.addingTimeInterval(-reach) ... end.addingTimeInterval(reach - 1)
    }

    /// The slots a dose at `takenAt` may be for: those of its day, and those of
    /// the evening before or the morning after that are near enough. At 00:10
    /// the dose of 23:30 is forty minutes late, not an extra one.
    public static func inReach(_ slots: [DaySlot], of takenAt: Date, calendar: Calendar) -> [DaySlot] {
        slots.filter {
            calendar.isDate($0.instant, inSameDayAs: takenAt)
                || abs($0.instant.timeIntervalSince(takenAt)) <= nearSlotCeilingMinutes * 60
        }
    }

    /// The slot a dose at `takenAt` is for, taken or skipped, among those in
    /// reach (``inReach(_:of:calendar:)``): the latest open one before it,
    /// however late (the server's `nearest-open-slot.ts`). The next one goes
    /// first only when it is due as well, at most an hour ahead, and nearer.
    /// The rule a tap follows (``MedicationTapDose``).
    ///
    /// A slot that yields at `takenAt` (``DaySlot/yieldsFrom``) is meant only
    /// when no other one has come or is at most six hours ahead.
    public static func meantSlot(takenAt: Date, daySlots: [DaySlot]) -> Slot? {
        let yields = { (slot: DaySlot) in slot.yieldsFrom.map { takenAt > $0 } ?? false }
        let first = dueFirst(takenAt: takenAt, daySlots.filter { !yields($0) })
        if let first, first.instant <= takenAt || first.gapMinutes <= nearSlotCeilingMinutes { return first }
        return dueFirst(takenAt: takenAt, daySlots.filter(yields)) ?? first
    }

    private static func dueFirst(takenAt: Date, _ daySlots: [DaySlot]) -> Slot? {
        let slots = daySlots
            .map { Slot(time: $0.time, instant: $0.instant, gapMinutes: abs($0.instant.timeIntervalSince(takenAt)) / 60) }
        let due = slots.filter { $0.instant <= takenAt }.max { $0.instant < $1.instant }
        let coming = slots.filter { $0.instant > takenAt }.min { $0.instant < $1.instant }
        guard let due, let coming else { return due ?? coming }
        return coming.gapMinutes <= onTimeMinutes && coming.gapMinutes < due.gapMinutes ? coming : due
    }

    /// The dose of the plan a take is for that names none, asked without the
    /// server: the one ``meantSlot(takenAt:daySlots:)`` gives, as long as
    /// nobody could mean another. With a second open dose within the on-time
    /// hour of the take only the exact minute tells the two apart; then it is
    /// `nil`, and the reminder of both stays. So does the reminder of a dose
    /// more than that hour ahead: the server binds a take that names no dose by
    /// the dose's window, and may book this one as an extra dose.
    public static func certainSlot(takenAt: Date, openSlots: [DaySlot]) -> Date? {
        guard let meant = meantSlot(takenAt: takenAt, daySlots: openSlots), classify(meant, takenAt: takenAt) != .extra,
              meant.instant.timeIntervalSince(takenAt) <= onTimeMinutes * 60 else { return nil }
        let onTime = openSlots.count { abs($0.instant.timeIntervalSince(takenAt)) <= onTimeMinutes * 60 }
        return onTime > 1 && meant.gapMinutes >= 1 ? nil : meant.instant
    }

    /// What is known of the chosen day's doses. "Not read" is not "none": a
    /// take offline used to go out as an extra dose, and the dose it was for
    /// stayed open and reminded again.
    public enum DayRead: Equatable, Sendable {
        case loading
        /// Offline, too slow, or a server without the route.
        case unknown
        case known([DaySlot])

        /// The open doses, once they are known.
        public var slots: [DaySlot]? {
            if case let .known(slots) = self { return slots }
            return nil
        }

        /// Only the doses a take or skip at `takenAt` may be for
        /// (``IntakeSlotAttribution/inReach(_:of:calendar:)``).
        public func inReach(of takenAt: Date, calendar: Calendar) -> DayRead {
            guard case let .known(slots) = self else { return self }
            return .known(IntakeSlotAttribution.inReach(slots, of: takenAt, calendar: calendar))
        }
    }

    /// ``resolve(takenAt:daySlots:skipped:countNear:)`` with what is known of
    /// the day.
    public static func resolve(
        takenAt: Date,
        day: DayRead,
        skipped: Bool,
        countNear: Bool
    ) -> IntakeSlotAttribution {
        guard let slots = day.slots else { return skipped ? .noSlot : .unresolved }
        return resolve(takenAt: takenAt, daySlots: slots, skipped: skipped, countNear: countNear)
    }

    /// ``resolve(takenAt:times:skipped:countNear:calendar:)`` on the server's
    /// slots of the day. No slots: an extra dose without `forceSlotInstant`.
    public static func resolve(
        takenAt: Date,
        daySlots: [DaySlot],
        skipped: Bool,
        countNear: Bool
    ) -> IntakeSlotAttribution {
        let meant = meantSlot(takenAt: takenAt, daySlots: daySlots)
        if skipped {
            // As far ahead as a take, and however late.
            guard let meant, classify(meant, takenAt: takenAt) != .extra else { return .noSlot }
            return .skip(meant)
        }
        switch (classify(meant, takenAt: takenAt), meant) {
        case let (.exact, slot?):
            return .slot(slot)
        case let (.near, slot?):
            return countNear ? .late(slot) : .extra(nearSlot: slot)
        default:
            return .extra(nearSlot: nil)
        }
    }

    // MARK: - Reading it

    /// The slot the take counts for (on time or late), if any.
    public var countedSlot: Slot? {
        switch self {
        case let .slot(slot), let .late(slot): slot
        default: nil
        }
    }

    /// The slot the "Count it for the 08:00 dose" switch names, if it shows.
    public var nearSlot: Slot? {
        switch self {
        case let .late(slot): slot
        case let .extra(nearSlot): nearSlot
        default: nil
        }
    }

    /// `scheduledFor` of the write: the slot of an on-time take or a skip.
    public var scheduledFor: Date? {
        switch self {
        case let .slot(slot), let .skip(slot): slot.instant
        default: nil
        }
    }

    /// `forceSlotInstant` of the write: the slot of a late take.
    public var forceSlotInstant: Date? {
        if case let .late(slot) = self { return slot.instant }
        return nil
    }

    /// The configured dose: the dose of the schedule the take counts for,
    /// when it names one (titration schedules differ per slot), else the
    /// medication's.
    public static func configuredDose(for medication: Medication, attribution: IntakeSlotAttribution) -> String {
        if let slot = attribution.countedSlot,
           let entry = medication.schedule.entries.first(where: {
               $0.cadence != .asNeeded && $0.effectiveTimes.contains(slot.time)
           }),
           let dose = entry.dose?.trimmingCharacters(in: .whitespacesAndNewlines),
           !dose.isEmpty
        {
            return dose
        }
        return medication.dose
    }
}

/// The fields the one intake form writes to `POST /api/medications/{id}/intake`
/// (server `MedicationIntakeRequest`): `skipped`, `takenAt`, the slot field of
/// the attribution, and `doseTaken` only when the dose deviates from the
/// configured one.
public struct IntakeFormWrite: Equatable, Sendable {
    public let skipped: Bool
    public let takenAt: Date
    public let scheduledFor: Date?
    public let forceSlotInstant: Date?
    /// Server 1.49.0: a take the form calls an extra dose says so
    /// (`extraDose: true`); without it the server binds a take that names no
    /// slot to the nearest open one within six hours.
    public let extraDose: Bool
    public let doseTaken: String?

    public init(
        attribution: IntakeSlotAttribution,
        takenAt: Date,
        skipped: Bool,
        dose: String,
        configuredDose: String
    ) {
        self.skipped = skipped
        self.takenAt = takenAt
        scheduledFor = attribution.scheduledFor
        forceSlotInstant = attribution.forceSlotInstant
        if case .extra = attribution { extraDose = !skipped } else { extraDose = false }
        let trimmed = dose.trimmingCharacters(in: .whitespacesAndNewlines)
        let configured = configuredDose.trimmingCharacters(in: .whitespacesAndNewlines)
        let deviates = !skipped && !trimmed.isEmpty && trimmed != configured
        doseTaken = deviates ? trimmed : nil
    }
}
