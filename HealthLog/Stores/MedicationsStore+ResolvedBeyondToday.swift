import Foundation

/// **D3 #4 — a dose resolved for another day's slot silences that slot too.**
///
/// The reminder completion and the critical-alarm reconcile read only the
/// server's today list, and the server files a row there by its
/// `scheduledFor`. A weekly dose taken on Saturday that the server binds to
/// Sunday's slot is not in Saturday's list, the device that recorded it gets
/// no confirmation push (the sender is left out), and on Sunday at 09:00 the
/// reminder and the critical alarm came for a dose already taken.
///
/// For every medication whose cadence is not daily, the store reads the
/// server's `dose-history` around today and keeps the slots it reports as
/// taken or skipped. After the app's own take or skip of such a medication the
/// window is read at once; the slot a single-route write answers with is noted
/// before that. Every change runs `onIntakesDidChange`, which completes the
/// reminders, withdraws delivered banners and reconciles the alarms.
///
/// **Server 1.49.0 (contract §3.4).** Behind `medication.resolved-slots` the
/// window comes from `GET /api/medications/resolved-slots` in one request
/// for all medications. Without the key, or when that read is refused, the
/// `dose-history` read per medication stays.
/// What the store knows about other days' resolved slots.
struct ResolvedBeyondToday {
    var slots: [MedicationReminderCompletion.ResolvedSlot] = []
    /// When each medication's window was last read, for the throttle.
    var readAt: [String: Date] = [:]
    /// When this process noted a slot from the answer of a write.
    var notedAt: [MedicationReminderCompletion.ResolvedSlot: Date] = [:]
    /// Where ``ResolvedSlotsRoute`` keeps the feature key (a test seam).
    var routeDefaults: UserDefaults = .standard
    /// M1: the slots the last process kept were taken over once.
    var adoptedStored = false

    func saysTheSame(as other: ResolvedBeyondToday) -> Bool {
        slots == other.slots && slots.map(\.wasTaken) == other.slots.map(\.wasTaken)
    }
}

/// **M1 — the resolved slots of other days outlive the process.**
///
/// They lived in memory only. A wake in a process iOS had just launched (a
/// HealthKit catch-up, a push without dose data, a reminder action of another
/// medication) ran the reminder top-up without a window read, knew no slot of
/// another day as resolved, and armed Sunday's alarm again for a weekly dose
/// taken on Saturday. The store writes every change here; a store that has
/// not read a medication's window yet counts what the last process knew.
/// Slots older than the window's look-back are dropped on read. Logout
/// clears it with the account.
struct ResolvedBeyondTodayLedger {
    static let defaultsKey = "hl.medications.resolvedBeyondToday"

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func read(now: Date = .now) -> [MedicationReminderCompletion.ResolvedSlot] {
        guard let data = defaults.data(forKey: Self.defaultsKey),
              let slots = try? JSONDecoder().decode([MedicationReminderCompletion.ResolvedSlot].self, from: data) else { return [] }
        let horizon = now.addingTimeInterval(-MedicationsStore.resolvedWindowLookBack)
        return slots.filter { $0.scheduledAt >= horizon }
    }

    func write(_ slots: [MedicationReminderCompletion.ResolvedSlot]) {
        guard !slots.isEmpty else {
            clear()
            return
        }
        guard let data = try? JSONEncoder().encode(slots) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    func clear() {
        defaults.removeObject(forKey: Self.defaultsKey)
    }
}

extension MedicationsStore {
    /// How far back the window reaches: yesterday's slots still have
    /// delivered banners to withdraw.
    nonisolated static let resolvedWindowLookBack: TimeInterval = 2 * 24 * 60 * 60
    /// How far ahead: a whole week, so a take bound to a slot up to a week
    /// out (every-N-weeks bands) is seen.
    nonisolated static let resolvedWindowLookAhead: TimeInterval = 8 * 24 * 60 * 60
    /// Loads within this span reuse the last read of a medication.
    nonisolated static let resolvedWindowThrottle: TimeInterval = 5 * 60

    /// **M1** — once per process, before the planners first read the slots of
    /// other days: the slots the last process kept, for every medication whose
    /// window this process has not read yet (a read in this process is newer).
    /// Only adds resolved slots, so a wake without a server answer can only
    /// suspend an alarm or reminder, never arm one for a dose already taken.
    func adoptStoredResolvedSlots(now: Date = .now) {
        dropAnsweredReopenings() // before the planners as well
        guard !beyondToday.adoptedStored, let ledger = beyondTodayLedger else { return }
        beyondToday.adoptedStored = true
        let stored = ledger.read(now: now)
        guard !stored.isEmpty else { return }
        let adopted = stored.filter { slot in
            beyondToday.readAt[slot.medicationId] == nil && !beyondToday.slots.contains(slot)
        }
        guard !adopted.isEmpty else { return }
        for slot in adopted {
            beyondToday.notedAt[slot] = slot.notedAt
        }
        beyondToday.slots += adopted
    }

    /// What the reminders of doses taken back are put back by
    /// (``MedicationReminderReopen``). A dose of today without a row opens only
    /// against today's list, one of a later day only against the slots the last
    /// process kept, and none in a wake that knows neither.
    func knownForReopening(now: Date = .now) -> MedicationReminderReopen.Known {
        adoptStoredResolvedSlots(now: now)
        let calendar = MedicationDueRule.calendar(timeZone: profileTimeZone)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
        return MedicationReminderReopen.Known(
            today: derivedTodayIntakes, resolved: allResolvedSlots, done: plannerResolvedSlots,
            medications: dueMedications.filter(MedicationReminderDeliveryPolicy.plansLocalReminder(for:)),
            opensFrom: wakeReconcileRemovesOnly ? nil : (hasListOfToday ? now.addingTimeInterval(-Self.reopenLookBack) : tomorrow)
        )
    }

    /// A phone west of the account's zone rings after the slot's own instant.
    private nonisolated static let reopenLookBack: TimeInterval = 26 * 60 * 60

    /// **#366 — today's own list decides about its doses.** A dose logged
    /// in the form is noted here, and nothing took the note back when the take
    /// was moved to another dose or deleted on the web: the dose was open
    /// again, and no surface named it. A slot with a row of its own in a list
    /// the server answered after the note (`askedAt`) follows that row. A slot
    /// without one (another day, an older server) stays as it is known.
    func settleBeyondToday(byListAskedAt askedAt: Date) {
        adoptStoredResolvedSlots()
        let settled = beyondToday.slots.compactMap { slot -> MedicationReminderCompletion.ResolvedSlot? in
            let known = max(beyondToday.notedAt[slot] ?? .distantPast, beyondToday.readAt[slot.medicationId] ?? .distantPast)
            let rows = todayIntakes.filter { $0.isDose(of: slot.medicationId, at: slot.scheduledAt) }
            guard known < askedAt, !rows.isEmpty, !rows.contains(where: { $0.status == .unknown }) else { return slot }
            guard let done = rows.first(where: { $0.status == .taken }) ?? rows.first(where: { $0.status == .skipped }) else { return nil }
            return .init(medicationId: slot.medicationId, scheduledAt: slot.scheduledAt, wasTaken: done.status == .taken)
        }
        beyondToday.slots = settled
    }

    /// Today's resolved slots and those of other days, once each.
    var allResolvedSlots: [MedicationReminderCompletion.ResolvedSlot] {
        Self.merging(MedicationReminderCompletion.resolvedSlots(in: derivedTodayIntakes), beyondToday.slots)
    }

    /// The taken or skipped slot rows of a `dose-history` ledger.
    nonisolated static func resolvedSlots(
        inLedger rows: [MedicationDoseHistoryRow],
        medicationId: String
    ) -> [MedicationReminderCompletion.ResolvedSlot] {
        rows.compactMap { row in
            guard row.kind == "slot" else { return nil }
            let wasTaken: Bool? = if let state = row.stateRaw?.lowercased() {
                state == "taken" ? true : (state == "skipped" ? false : nil)
            } else {
                switch row.status {
                case .takenOnTime, .takenLate: true
                case .skipped: false
                case .missed, .upcoming, .adHoc, nil: nil
                }
            }
            return wasTaken.map { .init(medicationId: medicationId, scheduledAt: row.at, wasTaken: $0) }
        }
    }

    /// Whether a medication needs the window: some entry is not daily (a
    /// daily dose lands in today's list). Reminders or not: the watch names
    /// the next dose of a medication without reminders too (#366).
    nonisolated static func needsResolvedWindow(_ medication: Medication) -> Bool {
        guard medication.countsAsActive, medication.tracksIntake, !medication.hasEndedCourseNow else { return false }
        return medication.schedule.entries.contains { entry in
            switch entry.cadence {
            case .daily, .asNeeded: false
            case let .legacy(days, intervalWeeks): intervalWeeks > 1 || !(days?.isEmpty ?? true)
            default: true
            }
        }
    }

    nonisolated static func merging(
        _ lhs: [MedicationReminderCompletion.ResolvedSlot],
        _ rhs: [MedicationReminderCompletion.ResolvedSlot]
    ) -> [MedicationReminderCompletion.ResolvedSlot] {
        var result = lhs
        for slot in rhs where !result.contains(slot) {
            result.append(slot)
        }
        return result
    }
}
